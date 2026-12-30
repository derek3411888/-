/************************************************************************
 * @description [RapidOcrOnnx](https://github.com/RapidAI/RapidOcrOnnx)
 * A cross platform OCR Library based on PaddleOCR & OnnxRuntime
 * @author thqby, RapidAI
 * @date 2024/08/07
 * @version 1.2.0 (PP-OCRv6 Medium recognition, IR 8)
 * @license Apache-2.0
 ***********************************************************************/

class RapidOcr {
	ptr := 0
	; 正式流程使用同一份本機辨識引擎。切服在 1.8 秒內需連續取樣，
	; 避免每次 OCR 重建大型模型。明確指定的測試模型與 DLL 不共用此實例。
	static shared := 0
	static Call(config?, dllpath?) {
		if IsSet(config) || IsSet(dllpath) || EnvGet('RAPIDOCR_MODELS') != ''
			return super.Call(config?, dllpath?)
		if !IsObject(this.shared)
			this.shared := super.Call()
		return this.shared
	}

	; 登入點擊只接受五秒內的畫面。啟動器單次推論已耗四秒時，
	; 預留一秒給前景、區服及輸入檢查。本次程序才切換，下一次啟動重新評估。
	; 僅替換正式共用實例，不覆寫外部模型或測試引擎。兩套字表的索引不可混用。
	static UseMobileIfSlow(engine, elapsedMs) {
		if elapsedMs < 4000 || !IsObject(this.shared) || engine != this.shared
			|| engine.HasOwnProp('mobileFallback') || EnvGet('RAPIDOCR_MODELS') != ''
			return false
		dir := this.ResolveDefaultModelsDir()
		rec := dir '\..\models_zh_hq\ch_PP-OCRv4_rec_mobile.onnx'
		keys := dir '\..\models_zh_hq\ppocr_keys_v1.txt'
		this.CheckAsset(rec, '48FC40F24F6D2A207A2B1091D3437EB3CC3EB6B676DC3EF9C37384005483683B')
		this.CheckAsset(keys, 'D917D7489D2C20D2E4CEE8C17068F8AC54F6EE406A04BF5AC3B1FF5DC38E1E52')
		; 偵測與方向模型沿用原檔，完整建立後才換掉引擎，避免初始化失敗留下半套狀態。
		mobile := super.Call({models:dir, rec:rec, keys:keys, numThread:this.InferenceThreads()})
		mobile.mobileFallback := true
		this.shared := mobile
		return true
	}

	; v6 Medium 字表的每一行對應固定輸出索引。空白與 CTC blank 由 DLL 補上，
	; 不允許手動附加中文字。模型只改用相容的 IR 8 標頭，未修改權重或運算。
	static CheckAsset(path, expected) {
		bytes := FileRead(path, 'RAW')
		digest := Buffer(32), length := 32
		if !DllCall('Crypt32\CryptHashCertificate2', 'wstr', 'SHA256', 'uint', 0, 'ptr', 0,
			'ptr', bytes, 'uint', bytes.Size, 'ptr', digest, 'uint*', &length) || length != 32
			throw Error('無法驗證 OCR 檔案：' path)
		hash := ''
		Loop 32
			hash .= Format('{:02X}', NumGet(digest, A_Index - 1, 'uchar'))
		if hash != expected
			throw Error('OCR 模型或字典版本不符，請重新取得完整更新包：' path)
	}

	static MediumConfig(dir) {
		; 正式安裝使用與 payload 分離的持久快取；離線開發可直接使用已驗證的同名模型。
		rec := dir '\multi_PP-OCRv6_rec_medium_ir8.onnx'
		if !FileExist(rec)
			rec := dir '\..\..\..\..\tools\ocr\multi_PP-OCRv6_rec_medium_ir8.onnx'
		keys := dir '\ppocrv6_keys.txt'
		this.CheckAsset(rec, '147EB8EA0CF81E5152881BE2664E0B83E6F04FEA8AFFAB5CC5878A4BF114C053')
		this.CheckAsset(keys, 'B5F2BFE2BDD9448429E3E82B51C789775D9B42F2403D082B00662EB77E401C5D')
		return {models:dir, rec:rec, keys:keys, numThread:this.InferenceThreads()}
	}

	; 正式與備援採相同執行緒上限，保留遊戲與 LRMCAI 的運算空間。
	static InferenceThreads() {
		return Min(8, Max(1, DllCall('Kernel32\GetActiveProcessorCount', 'ushort', 0xffff, 'uint') // 2))
	}

	/**
	 * @param {Map|Object} config Set det, rec, cls model location path, keys.txt path, thread number.
	 * @param {String} [config.models] dir of model files
	 * @param {String} [config.det] model file name of det
	 * @param {String} [config.rec] model file name of rec
	 * @param {String} [config.keys] keys file name
	 * @param {String} [config.cls] model file name of cls
	 * @param {Integer} [config.numThread] The thread number, default: 2
	 * @param {String} dllpath The path of RapidOcrOnnx.dll
	 * @example
	 * param := RapidOcr.OcrParam()
	 * param.doAngle := false ;, param.maxSideLen := 300
	 * ocr := RapidOcr({ models: A_ScriptDir '\models' })
	 * MsgBox ocr.ocr_from_file('1.jpg', param)
	 */
	__New(config?, dllpath?) {
		static init := 0
		if (!init) {
			init := DllCall('LoadLibrary', 'str', dllpath ?? A_LineFile '\..\' (A_PtrSize * 8) 'bit\RapidOcrOnnx.dll', 'ptr')
			if (!init)
				Throw OSError()
		}
		defaultModels := RapidOcr.ResolveDefaultModelsDir()
		if !IsSet(config)
			config := { models: defaultModels }
		else if !HasProp(config, 'models')
			config.models := defaultModels
		; 只接受正式配套的 Medium 版本，不能自動載入其他未驗證的 v5／v6 圖。
		if !config.HasOwnProp('rec') && RegExMatch(config.models, 'i)[\\/]models_v6_medium[\\/]?$') {
			official := RapidOcr.MediumConfig(config.models)
			if config.HasOwnProp('numThread')
				official.numThread := config.numThread
			config := official
		}
		if !FileExist(config.models) 
			config.models := unset
		det_model := cls_model := rec_model := keys_dict := '', numThread := 2
		for k, v in (config is Map ? config : config.OwnProps()) {
			switch k, false {
				case 'det', 'cls', 'rec': %k%_model := v
				case 'keys', 'dict': keys_dict := v
				case 'det_model', 'cls_model', 'rec_model', 'keys_dict', 'numThread': %k% := v
				case 'models', 'modelpath':
					if !(v ~= '[/\\]$')
						v .= '\'
					if !keys_dict {
						loop files v '*.txt'
							if A_LoopFileName ~= 'i)_(keys|dict)[_.]' {
								keys_dict := A_LoopFileFullPath
								break
							}
					}
					modelCandidates := Map('det', [], 'cls', [], 'rec', [])
					loop files v '*.onnx' {
						if RegExMatch(A_LoopFileName, 'i)_(det|cls|rec)[_.]', &m)
							modelCandidates[m[1]].Push(A_LoopFileFullPath)
					}
					if !det_model
						det_model := RapidOcr.SelectPreferredModelPath(modelCandidates['det'], 'det')
					if !cls_model
						cls_model := RapidOcr.SelectPreferredModelPath(modelCandidates['cls'], 'cls')
					if !rec_model
						rec_model := RapidOcr.SelectPreferredModelPath(modelCandidates['rec'], 'rec')
			}
		}
		for k in ['keys_dict', 'det_model', 'cls_model', 'rec_model']
			if !%k% {
				if k != 'cls_model'
					Throw ValueError('No value is specified: ' k)
			} else if !FileExist(%k%)
				Throw TargetError('file "' k '" does not exist')
		this.ptr := DllCall('RapidOcrOnnx\OcrInit', 'str', det_model, 'str', cls_model, 'str', rec_model, 'str', keys_dict, 'int', numThread, 'ptr')
		if !this.ptr
			throw Error('RapidOCR 初始化失敗，請核對完整模型與字典。')
	}
	__Delete() => this.ptr && DllCall('RapidOcrOnnx\OcrDestroy', 'ptr', this)

	static ResolveDefaultModelsDir() {
		baseDir := A_LineFile '\..\'
		envModels := EnvGet('RAPIDOCR_MODELS')
		if (envModels != '' && DirExist(envModels))
			return envModels

		return baseDir 'models_v6_medium'
	}

	static SelectPreferredModelPath(candidates, role) {
		if !IsObject(candidates) || (candidates.Length = 0)
			return ''

		bestPath := ''
		bestScore := -2147483648
		for path in candidates {
			; 未轉換的 v5／v6 使用較新的 IR，只有上面核對過的專用組合可載入。
			; 明確略過，避免使用者額外放入新模型後初始化直接崩潰。
			if RegExMatch(StrLower(path), 'pp[-_]?ocrv?[56]|ocrv[56]')
				continue
			score := RapidOcr.ScoreModelPath(path, role)
			if (score > bestScore) {
				bestScore := score
				bestPath := path
			}
		}
		return bestPath
	}

	static DescribeDefaultModels() {
		dir := RapidOcr.ResolveDefaultModelsDir()
		files := []
		loop files dir '\*.onnx', 'F'
			files.Push(A_LoopFileName)
		if RegExMatch(dir, 'i)[\\/]models_v6_medium[\\/]?$') && !FileExist(dir '\multi_PP-OCRv6_rec_medium_ir8.onnx')
			files.Push('PP-OCRv6 Medium（安裝目錄 tools\ocr）')
		text := 'dir=' dir
		for name in files
			text .= ' | ' name
		return text
	}

	static ScoreModelPath(path, role) {
		name := StrLower(path)
		score := 0

		if InStr(name, 'server')
			score += 500
		if InStr(name, 'v5')
			score += 400
		else if InStr(name, 'v4')
			score += 300
		else if InStr(name, 'v3')
			score += 200
		if InStr(name, 'chinese_cht') || InStr(name, 'traditional') || InStr(name, 'tw')
			score += 120
		if InStr(name, 'chinese') || InStr(name, 'ppocr') || InStr(name, 'ch_')
			score += 80
		if InStr(name, 'mobile')
			score -= 40
		if InStr(name, 'lite')
			score -= 20

		switch role, false {
			case 'det':
				if InStr(name, '_det')
					score += 50
			case 'cls':
				if InStr(name, '_cls')
					score += 50
			case 'rec':
				if InStr(name, '_rec')
					score += 50
		}

		return score
	}

	static __cb(i) {
		static cbs := [
			{ ptr: CallbackCreate(get_text), __Delete: this => CallbackFree(this.ptr) },
			{ ptr: CallbackCreate(get_result), __Delete: this => CallbackFree(this.ptr) },
		]
		return cbs[i]
		get_text(userdata, ptext, presult) => %ObjFromPtrAddRef(userdata)% := StrGet(ptext, 'utf-8')
		get_result(userdata, ptext, presult) {
			result := %ObjFromPtrAddRef(userdata)% := RapidOcr.OcrResult(presult)
			result.text := StrGet(ptext, 'utf-8')
			return result
		}
	}

	; opencv4.8.0 Mat
	ocr_from_mat(mat, param := 0, allresult := false) => DllCall('RapidOcrOnnx\OcrDetectMat', 'ptr', this, 'ptr', mat, 'ptr', param, 'ptr', RapidOcr.__cb(2 - !allresult), 'ptr', ObjPtr(&res)) ? res : (allresult ? [] : '')

	; path of pic
	ocr_from_file(picpath, param := 0, allresult := false) => DllCall('RapidOcrOnnx\OcrDetectFile', 'ptr', this, 'astr', picpath, 'ptr', param, 'ptr', RapidOcr.__cb(2 - !allresult), 'ptr', ObjPtr(&res)) ? res : (allresult ? [] : '')

	; Image binary data
	ocr_from_binary(data, size, param := 0, allresult := false) => DllCall('RapidOcrOnnx\OcrDetectBinary', 'ptr', this, 'ptr', data, 'uptr', size, 'ptr', param, 'ptr', RapidOcr.__cb(2 - !allresult), 'ptr', ObjPtr(&res)) ? res : (allresult ? [] : '')

	; `struct BITMAP_DATA { void *bits; uint pitch; int width, height, bytespixel;};`
	ocr_from_bitmapdata(data, param := 0, allresult := false) => DllCall('RapidOcrOnnx\OcrDetectBitmapData', 'ptr', this, 'ptr', data, 'ptr', param, 'ptr', RapidOcr.__cb(2 - !allresult), 'ptr', ObjPtr(&res)) ? res : (allresult ? [] : '')

	class OcrParam extends Buffer {
		__New(param?) {
			super.__New(42, 0)
			p := NumPut('int', 50, 'int', 1024, 'float', 0.6, 'float', 0.3, 'float', 2.0, this)
			if !IsSet(param)
				return NumPut('int', 1, 'int', 1, p)
			for k, v in (param is Map ? param : param.OwnProps())
				if this.Base.HasOwnProp(k)
					this.%k% := v
		}
		; default: 50
		padding {
			get => NumGet(this, 0, 'int')
			set => NumPut('int', Value, this, 0)
		}
		; default: 1024
		maxSideLen {
			get => NumGet(this, 4, 'int')
			set => NumPut('int', Value, this, 4)
		}
		; default: 0.5
		boxScoreThresh {
			get => NumGet(this, 8, 'float')
			set => NumPut('float', Value, this, 8)
		}
		; default: 0.3
		boxThresh {
			get => NumGet(this, 12, 'float')
			set => NumPut('float', Value, this, 12)
		}
		; default: 1.6
		unClipRatio {
			get => NumGet(this, 16, 'float')
			set => NumPut('float', Value, this, 16)
		}
		; default: false
		doAngle {
			get => NumGet(this, 20, 'int')
			set => NumPut('int', Value, this, 20)
		}
		; default: false
		mostAngle {
			get => NumGet(this, 24, 'int')
			set => NumPut('int', Value, this, 24)
		}
		; Output path of image with the boxes
		outputPath {
			get => StrGet(NumGet(this, 24 + A_PtrSize, 'ptr') || StrPtr(''), 'cp0')
			set => (StrPut(Value, this.__outputbuf := Buffer(StrPut(Value, 'cp0')), 'cp0'), NumPut('ptr', this.__outputbuf.Ptr, this, 24 + A_PtrSize))
		}
	}

	class OcrResult extends Array {
		__New(ptr) {
			this.dbNetTime := NumGet(ptr, 'double')
			this.detectTime := NumGet(ptr, 8, 'double')
			read_vector(this, &ptr += 16, read_textblock)
			align(ptr, begin, to_align) => begin + ((ptr - begin + --to_align) & ~to_align)
			read_textblock(&ptr, begin := ptr) => {
				boxPoint: read_vector([], &ptr, read_point),
				boxScore: read_float(&ptr),
				angleIndex: read_int(&ptr),
				angleScore: read_float(&ptr),
				angleTime: read_double(&ptr := align(ptr, begin, 8)),
				text: read_string(&ptr),
				charScores: read_vector([], &ptr, read_float),
				crnnTime: read_double(&ptr := align(ptr, begin, 8)),
				blockTime: read_double(&ptr)
			}
			read_double(&ptr) => (v := NumGet(ptr, 'double'), ptr += 8, v)
			read_float(&ptr) => (v := NumGet(ptr, 'float'), ptr += 4, v)
			read_int(&ptr) => (v := NumGet(ptr, 'int'), ptr += 4, v)
			read_point(&ptr) => { x: read_int(&ptr), y: read_int(&ptr) }
			read_string(&ptr) {
				static size := 2 * A_PtrSize + 16
				sz := NumGet(ptr + 16, 'uptr'), p := sz < 16 ? ptr : NumGet(ptr, 'ptr'), ptr += size
				s := StrGet(p, sz, 'utf-8')
				return s
			}
			read_vector(arr, &ptr, read_element) {
				static size := 3 * A_PtrSize
				pend := NumGet(ptr, A_PtrSize, 'ptr'), p := NumGet(ptr, 'ptr'), ptr += size
				while p < pend
					arr.Push(read_element(&p))
				return arr
			}
		}
	}
}
