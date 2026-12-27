import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import vm from "node:vm";

const readProjectFile = (relativePath) => readFileSync(
  new URL(`../../${relativePath}`, import.meta.url),
  "utf8",
);

// 公開版本不再渲染監控儀表板或遠端求助。診斷資料必須只來自選定裝置的本輪狀態。
test("GitHub Pages 保留單檔錄影、事件及歷史，不啟用其他背景訂閱", () => {
  const html = readProjectFile("remote-control-web/index.html");
  const script = readProjectFile("remote-control-web/app.js");
  const styles = readProjectFile("remote-control-web/styles.css");
  assert.doesNotMatch(html + script + styles, /codex|performanceJson|perfFps|performance-kpis|recordingPaths|settingsMailEnabled/i);
  for (const id of ["recordingStatusTitle","runtimeEventsBody","historyBody","latestScreenshot","verifiedServer"])
    assert.ok(html.includes('id="' + id + '"'));
  assert.match(html,/class="card recording-card recording-details"/);
  assert.equal((script.match(/\bonSnapshot\s*\(/g) || []).length,2);
  const build = script.match(/const WEB_BUILD = "([^"]+)";/)?.[1];
  assert.ok(build && html.includes("app.js?v=" + build));
});

test("主程式不啟動效能採集，公開心跳只提供必要資料", () => {
  const main = readProjectFile("payload/全自動.ahk");
  const firestore = readProjectFile("payload/RemoteControlFirestore.ahk");
  const direct = firestore.match(/^RC_PatchDirectHeartbeat\(.*?^\}/ms)[0];
  assert.doesNotMatch(main + firestore,/PerformanceTelemetry_|performanceSchemaVersion|performanceJson/);
  assert.doesNotMatch(direct,/recordingFinalPath|recordingDestinationDir|recentLogExcerpt|mailNotify|smtp|ffmpeg_args/i);
  assert.match(direct,/RC_BuildRecentEventsJson\(true\)/);
  assert.match(direct,/directInfo/);
  const preview = main.match(/^PublishVerifiedGamePreview\(.*?^\}/ms)[0];
  assert.match(preview,/GMHost_GameIdentityKey/);
  assert.match(preview,/GamePreviewCrop\(frame\)/);
  assert.doesNotMatch(preview,/Screenshot:|latestPath|ImagePutFile/);
  assert.match(main,/GamePreviewCrop\(frame\) \{[^}]+frame\.height\*0\.85/);
  assert.match(main,/GMHost_DismissAfterGameExit\(\)/);
});

test("遊戲畫面只接受當前輪次、相符的裝置和已遮罩格式", () => {
  const source = readProjectFile("remote-control-web/app.js");
  const client = { directControlVersion:2, directSession:"this", effectiveRuntimeDiagnosticsEnabled:true,
    effectiveRuntimeDiagnosticsIntervalSec:60 };
  const media = { clientUid:"PC", gameSession:"this", docKind:"game-window-v2", latestScreenshotAt:Date.now() };
  const context = vm.createContext({ Date, Number, Math, pcDropdown:{value:"PC"}, selectedMediaClientId:"PC",
    selectedClientData:()=>client, selectedMediaData:media, isClientOnline:()=>true });
  vm.runInContext(source.match(/^function currentMediaData\(.*?^\}/ms)[0],context);
  assert.equal(context.currentMediaData(),media);
  for (const patch of [{clientUid:"other"},{gameSession:"old"},{docKind:"media"},{latestScreenshotAt:0}]) {
    context.selectedMediaData = { ...media, ...patch };
    assert.equal(context.currentMediaData(),null);
  }
  context.selectedMediaData=media;
  client.effectiveRuntimeDiagnosticsEnabled=false;
  assert.equal(context.currentMediaData(),null);
  client.effectiveRuntimeDiagnosticsEnabled=true;
  context.isClientOnline=()=>false;
  assert.equal(context.currentMediaData(),null);
});
