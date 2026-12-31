using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Runtime.InteropServices;
using Microsoft.ML.OnnxRuntime;
using Microsoft.ML.OnnxRuntime.Tensors;

namespace Wuthering.Native
{
    // 每次分析使用獨立、短命的 CPU 程序。只接受本機管線傳入的縮圖，
    // 不讀設定、不發網路請求、不寫畫面，也沒有任何按鍵或滑鼠操作能力。
    internal static class LrmVision
    {
        internal const int Side = 224, Features = 512;
        static readonly float[] Mean = { .48145466f, .4578275f, .40821073f };
        static readonly float[] Std = { .26862954f, .26130258f, .27577711f };

        internal static SessionOptions Cpu()
        {
            var o = new SessionOptions();
            o.IntraOpNumThreads = Math.Min(2, Environment.ProcessorCount);
            o.InterOpNumThreads = 1;
            o.ExecutionMode = ExecutionMode.ORT_SEQUENTIAL;
            o.LogSeverityLevel = OrtLoggingLevel.ORT_LOGGING_LEVEL_ERROR;
            o.AddSessionConfigEntry("session.intra_op.allow_spinning", "0");
            return o;
        }

        internal static float[] Unit(float[] vector)
        {
            double length = Math.Sqrt(vector.Sum(x => (double)x * x));
            if (vector.Length != Features || !(length > 0) || Double.IsInfinity(length))
                throw new InvalidDataException();
            for (int i = 0; i < vector.Length; i++) vector[i] = (float)(vector[i] / length);
            return vector;
        }

        // 中央視圖符合原模型預處理，保留全寬的視圖補看左側標題及右側的選項。
        // 兩者採同一張截圖，避免切換畫面後誤把不同場景合併。
        internal static float[] Pixels(Bitmap src, bool fit)
        {
            using (var view = new Bitmap(Side, Side, PixelFormat.Format24bppRgb))
            {
                using (var g = Graphics.FromImage(view))
                using (var attr = new ImageAttributes())
                {
                    g.Clear(Color.FromArgb(123, 117, 104));
                    g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                    g.PixelOffsetMode = PixelOffsetMode.Half;
                    attr.SetWrapMode(WrapMode.TileFlipXY);
                    double k = (double)Side / (fit ? Math.Max(src.Width, src.Height) : Math.Min(src.Width, src.Height));
                    int w = (int)Math.Round(src.Width * k), h = (int)Math.Round(src.Height * k);
                    g.DrawImage(src, new Rectangle((Side-w)/2, (Side-h)/2, w, h),
                        0, 0, src.Width, src.Height, GraphicsUnit.Pixel, attr);
                }
                // GDI 的 BGR 依模型規格轉成 RGB 三層，保留原始浮點正規化常數。
                var values = new float[3 * Side * Side];
                var bits = view.LockBits(new Rectangle(0, 0, Side, Side), ImageLockMode.ReadOnly, PixelFormat.Format24bppRgb);
                try
                {
                    byte[] row = new byte[3 * Side];
                    for (int y = 0; y < Side; y++)
                    {
                        Marshal.Copy(IntPtr.Add(bits.Scan0, y * bits.Stride), row, 0, row.Length);
                        for (int x = 0; x < Side; x++)
                            for (int c = 0; c < 3; c++)
                                values[(c * Side + y) * Side + x] = (row[x*3+2-c] / 255f - Mean[c]) / Std[c];
                    }
                }
                finally { view.UnlockBits(bits); }
                return values;
            }
        }

        // 模型在純黑截圖仍可能給出高分。先排除全透明、幾乎同色和缺乏亮部的畫面。
        internal static bool HasContent(Bitmap image)
        {
            int count = 0, visible = 0;
            double sum = 0, squares = 0;
            for (int y = 3; y < image.Height; y += 7)
                for (int x = 3; x < image.Width; x += 7)
                {
                    var pixel = image.GetPixel(x, y);
                    if (pixel.A < 128) continue;
                    int value = (pixel.R * 3 + pixel.G * 6 + pixel.B) / 10;
                    count++;
                    sum += value;
                    squares += value * value;
                    if (value > 36) visible++;
                }
            return count >= 120 && visible >= count / 16 && squares / count - Math.Pow(sum / count, 2) >= 100;
        }

        static float[] Encode(InferenceSession session, Bitmap image, bool fit)
        {
            var t = new DenseTensor<float>(Pixels(image, fit), new int[] {1, 3, Side, Side});
            using (var output = session.Run(new[] { NamedOnnxValue.CreateFromTensor("pixel_values", t) }))
                return Unit(output.Single(x => x.Name == "image_embeds").AsEnumerable<float>().ToArray());
        }

        // 只回報固定類別、相似度、第一與第二名差距及兩視圖是否一致。
        // 餘弦相似度並非機率；允許模型回答未知，實際是否准許處置由腳本另行判斷。
        internal static string Classify(Bitmap image, InferenceSession session, Stream vectors)
        {
            var center = Encode(session, image, false);
            var full = Encode(session, image, true);
            string first = "", central = "", wide = "";
            double aMax = -2, bMax = -2, best = -2, second = -2;
            using (var reader = new BinaryReader(vectors))
            {
                int count = reader.ReadInt32();
                if (count < 2 || count > 64) throw new InvalidDataException();
                for (int i = 0; i < count; i++)
                {
                    string tag = reader.ReadString();
                    double a = 0, b = 0;
                    for (int j = 0; j < Features; j++)
                    {
                        double x = reader.ReadSingle();
                        a += center[j]*x;
                        b += full[j]*x;
                    }
                    if (a > aMax) { aMax = a; central = tag; }
                    if (b > bMax) { bMax = b; wide = tag; }
                    double mix = a * .55 + b * .45;
                    if (mix > best) { second = best; best = mix; first = tag; }
                    else if (mix > second) second = mix;
                }
            }
            return String.Format(CultureInfo.InvariantCulture, "{0}|{1}|{2}|{3}",
                first, (int)Math.Round(best*10000), (int)Math.Round((best-second)*10000), central == wide ? 1 : 0);
        }

        internal static int Main(string[] args)
        {
            try
            {
                if (args.Length != 1 || args[0] != "vision") return 64;
                // 輸入固定為 640 像素以內的本機遊戲預覽。模型和文字向量均編進同一個 EXE。
                var input = Console.In.ReadToEnd();
                if (input.Length < 64 || input.Length > 1000000) return 64;
                using (var data = new MemoryStream(Convert.FromBase64String(input)))
                using (var image = new Bitmap(data))
                {
                    if (image.Width < 128 || image.Height < 96 || image.Width > 640 || image.Height > 640)
                        return 64;
                    if (!HasContent(image)) return 65;
                    var assembly = Assembly.GetExecutingAssembly();
                    using (var stream = assembly.GetManifestResourceStream("TinyCLIP"))
                    using (var model = new BinaryReader(stream))
                    using (var options = Cpu())
                    using (var session = new InferenceSession(model.ReadBytes((int)stream.Length), options))
                    {
                        string result = Classify(image, session, assembly.GetManifestResourceStream("Labels"));
                        Console.Write("{\"ok\":true,\"exitCode\":0,\"message\":\"" + result + "\"}");
                    }
                }
                return 0;
            }
            catch (Exception)
            {
                // 模型、圖片或本機 CPU 元件不可用時明確失敗，不把例外中的檔名或影像帶回網頁。
                Console.Write("{\"ok\":false,\"exitCode\":70,\"code\":\"vision_unavailable\"}");
                return 70;
            }
        }
    }
}
