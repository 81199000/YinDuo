# 音多双核心重构：方案与摸底结论（t_f91c6606 交接稿）

> 本文件是第一轮 worker 的摸底产出，代码还没动。下一轮直接按这里开工，不用重新摸底。

## 现状基线（9eaa264 → 已合 origin/main 7808da0）
- YinDuo arm64 模拟器 BUILD SUCCEEDED（fbc87a9 / 9eaa264 上验过）。
- `scripts/test-*.sh` 33 个：26 过 / 7 个**改动前就失败**（不是重构造成的，别背锅）：
  - agg-explore（「推进页没开右滑返回」接线断言过期）
  - coverflow（`FoldCoverStyle.whole` 已删）
  - font-glyphs（本机缺 fontTools）
  - lan-login（要 `SIM=<UDID>` 或 `--static`）
  - logout-all（断言 Song.swift 里的旧写法）
  - lyric-translation（断言 `async let lyric = platformLyricBundle`）
  - queue-menu（`DeviceForm` 找不到）
- 阶段 4 要跑的播放 / 今天页相关项：agg-today、agg-fusion、agg-core、crossfade、warm-cache、play-queue、lyrics-bridge、platform-sources、download、listening-mode、caption-resume、cover-resident、capsule-paging、panel-gestures、settings-tab。

## 依赖面
- 35 个文件 `import CodaCore`。重灾区：PanelTabs 57 处 YD 符号、Song 53、AggSourceSheet 43、AggDownload 34、AggArtistPage 29、AggMinePage 27、SongMenu 22、AggTodayPage / TodayPager 21、PlatformSources 21。
- 只 import 不用（直接删 import 即可）：EffectsSheet、AggTodayTiles、DockVinyl、Scrubber、AggShared、PlayQueue。
- `Shared/NowPlayingActivity.swift` 的 YDNowPlayingAttributes / YDLiveControl 不属于 CodaCore，LiveNowPlaying 留在 App。
- QishuiTunerNode 自带 `#if canImport(CQishuiTuner)` 回退，可留 App；QishuiTuner 包只挂 YinDuo target（Packages/QishuiTuner/xcodegen.yml）。

## 定下来的方案

### 1. 中立模型 + 协议（App/Core/，两核共用）
- `typealias` 不行（ChiYin 没有 YDSong）。在 App/Core 定义 `struct CoreSong { id, provider, trackID, title, artist, album, coverURL, duration }`：字段和 YDSong / 池音 Track 的公共部分一一对应。
  - YinDuo 核心里加 `extension CoreSong { init(_ s: YDSong) }` 和 `var yd: YDSong`。桥接方式：`YDSong.restored(...)` / `.local(...)` 已是 public 构造入口，**不用改子模块**。
- `CoreTrackInfo`：照搬 YDTrackInfo 字段（lyricist / composer / liked / likeCount / commentCount / shareCount / bestQuality / shareURL / chorusStart / chorusDuration / albumName / albumCover / releaseDate / albumTrackCount / genre / playCount）。player.info 改用它。
- `CoreGear { key, title, … }`、`CoreEffectPreset { key, title, subtitle }`：EffectsSheet 只认这两样。真正的 YDAudioEffect 留在核心里，由核心调 `QishuiTunerNode.unit(..)?.setConfig(json)`。
- `protocol MusicCore`（以池音 MusicSource 为起点）：
  - `var capabilities: CoreCapabilities`，OptionSet 包含：comments / like / likeOnePlatform / download / borrow / streaming / login / aggregateToday / feed / gears / qishuiEffects / platformBadge / explore / lanLogin。
  - 方法：`prepare(_ song) async throws -> NowSong`；`trackInfo`；`like`；`startFeed` / `nextFeed`（feed 能力）；`gears` / `effects`；`onPlatformsChanged`。
  - SongPlayer 只持有 `let core: MusicCore`，入口 `AppCore.make()` 由各 target 的核心目录各自提供一份同名实现（YinDuo 核心 / Official 核心里各有 `AppCore.swift`）。**编译期按 target 选，不写 `if 是音多`。**
- 界面一律用能力判断，例如 `if player.core.capabilities.contains(.comments)`。

### 2. Song.swift 拆法
- **留在 App 共用**：LyricLine / YRC / LRC / LyricTranslation（1–127 行）、AppFonts、NowPlaying、SongPlayer 骨架（队列、jump、交叉淡化、EQ、外放、睡眠淡出、energy、PlayQueueEdit 调用）。
- **搬到 Cores/YinDuo/YinDuoPlayback.swift**：
  - feed / playFeed / startFusionIfIdle / extendFeed / fillWarmBackup / warmTick
  - 借源角标三件套（borrowKey / borrowFlash / borrowedNote 的计算）
  - platformsChanged / pruneQueueAfterLogout
  - YDAggOffline / YDAggPlayability 失败跳歌决策
  - toggleLike / like(only:)
  - effectCatalog / smartEffect / gears 拉取
  - 实现方式：核心提供 `afterLoad(song, sameTrack)`、`failureDecision(...)`、`queueFilter(...)` 这几个钩子，SongPlayer 调钩子。
- 设置键原样保留：qishuiGear、qishuiFX、speakerFX、eqGains、eqPreset、aggUI、panelTab、carLyrics。

### 3. 搬家清单（→ Cores/YinDuo/）
- 整个 `App/Aggregate/`（14 个文件）
- PanelTabs、MusicSheet、LanLoginPage、PlatformSources、QishuiSource（NowSong / AudioFileQuality 先抽回 App/Core/NowSong.swift，NowSong 里的 `stream` 改成协议 `AudioStreamHandle`）
- StreamingAudio、WarmCache
- AlbumCard 里的 CommentsSheet / CommentsPanel / CapsuleDownload / AggSourceEntry
- SongMenu 里的 download、加歌单、YDAggSongMenu 部分
- FCFeedbackApp 的 nickname 段
- YinDuoApp 里的 AggDebug / LanLoginHost / QishuiVerificationSheet / YDQishui.$isLoggedIn / YDPlatforms.$expired / YDDownload.resumeAfterForeground
  - 做法：收进 `YinDuoCoreScene: ViewModifier`，Official 核心给一个空 modifier。
- MusicDock 的 `enum Platform`（读 YDQishui / YDPlatforms 登录态）搬核心；MusicDock 的推进页（AggExplorePage / AggDownloadsPage / CommentsPanel / TodayPager / AggListeningModeChip / 借源角标）改成 `core.panelPages` 这类 `@ViewBuilder` 槽位，由核心提供。
- MusicPanel 的 Tab 内容（今天 / 搜索 / 歌手 / 我的）由核心提供：YinDuo 给 Agg* 页，Official 给池音 BrowseViews / PanelPages。
- CoverFlow 的 YDCoverFlowGeometry.flipDuration / flipEased：把公式抄到 App（eased 公式和 Timing 0.62 / 0.34 / 0.46 / 0.28 见子模块 CoverFlowFlip），删掉 CodaCore 依赖，数值不变；FoldFlowDemo 的 `.demo` 改成造 CoreSong。
- **测试脚本硬编码路径要同步改**：agg-*、logout-all、lyric-translation、lyrics-bridge、platform-sources、queue-menu、settings-tab、warm-cache、night-moon、lan-login、login-channels 都写死了 `App/...` 路径。

### 4. ChiYin target（project.yml）
- `sources: [App, Shared, Cores/Official]`，依赖 PondKit。不链接 Coda / QishuiTuner。
- bundle `me.rrmm.pondplayer`，显示名「池音」，`INFOPLIST_KEY_NSAppleMusicUsageDescription`，MARKETING_VERSION 与 YinDuo 同为 "2.1"（建议 project.yml 用 `settingGroups` 共用一份，避免两处手改）。
- 不挂 YinDuoLive，也不跑 set-build-number（该脚本按 YinDuo 定制，先不碰）。
- 从池音复制进 Cores/Official：Core/{AppleMusicSource, LRCLibClient, SubsonicSource, LocalFilesSource, DemoSource, Track, SourceStore, PondLog, MusicSource}、BrowseViews、PanelPages（LibraryNav / LibraryDetailPage）、SettingsPages 的 Apple Music 段。
  - Track 映射到 CoreSong。
  - AppleMusic 走 `ApplicationMusicPlayer` 的外部播放分支：SongPlayer 加 `isExternal`，currentTime / duration / toggle / seek / energy 按 isExternal 分支，对应池音 SongPlayer:247–520。

### ChiYin 预计缺的能力（按能力隐藏）
评论、多平台收藏 / 单家收藏、下载管理、借源角标、边下边播、汽水档位 / 汽水音效、聚合今天页 / 听歌模式、歌单广场 / 排行榜、局域网扫码登录、登录失效弹窗、反馈里的平台昵称。均衡器、外放增强、睡眠、歌词、鱼池、封面流共用不缺。

### 已知风险
- MusicDock（1018 行）和 Song.swift 是 main 上的热点文件。main 上这两个文件改动频繁，拆分期间冲突概率高。建议拆成小步，每步都合一次 main。
- 改了 App 路径后，十多个测试脚本的路径要同步改，否则会出现假失败。

## 怎么给某个核心单独加功能 / 共用界面怎么加能力开关

目录分工：`App/` 两个 target 都编译（共用界面）；`Cores/YinDuo/` 只进 YinDuo target（能链接 CodaCore）；`Cores/Official/` 只进 ChiYin target（不能 `import CodaCore`）。两边靠**同名类型**在编译期选，界面代码里不写 `if 是音多`。

### A. 只给一个核心加功能（界面别的核心不需要）
1. 代码全部放在该核心目录里，比如音多新页面放 `Cores/YinDuo/`，Apple Music 专属逻辑放 `Cores/Official/`。
2. 如果界面要挂进入口，就走已有槽位：`CoreSlots.panelContent / pushPage / queuePage / capsuleActions / listeningModeChip / albumSourceEntry / songMenuOverlay / wideCardStrip / commentsPage / downloadsPage`。只改自己这边的槽位实现，另一边保持 `EmptyView()` 或原样。
3. 根视图上要挂的弹层、监听（登录、回前台续下载之类）放进该核心的 `CoreScene` modifier（音多是 `YinDuoCoreScene`，官方核心是空的 `CoreScene`）。
4. 自检：两个 scheme 都要编译。另一边编不过，说明 `App/` 里漏写了只属于这个核心的符号。

### B. 共用界面里加一个入口，但只有部分核心支持（能力开关）
1. 在 `App/Core/CoreCapabilities.swift` 加一位，比如 `static let lyricsShare = Self(rawValue: 1 << 14)`，位号接着往下排，别改已有位。
2. 在支持它的核心里把能力声明上：音多在 `Cores/YinDuo/YinDuoCore.swift` 的 `capabilities`，官方核心在 `Cores/Official/OfficialCore.swift`（现在是 `[]`）。
3. 界面按能力判断：`if player.core.capabilities.contains(.lyricsShare) { … }`，不支持的核心就不显示入口。
4. 动作本身如果要核心干活，就在 `App/Core/MusicCore.swift` 的协议里加方法，并在 `extension MusicCore` 里给默认实现（空操作或抛"不支持"）。这样只有支持的核心需要覆盖，另一边不用改。
5. 入口长得两边差别很大时，就别用能力开关了，改成新加一个 `CoreSlots.xxx` 槽位：两边各写一份同名同签名的 static func，不支持的那边给 `EmptyView()`。

### C. 两边都要的通用能力（均衡器、歌词、鱼池、封面流这一类）
直接写在 `App/`。只能用 `CoreSong / CoreTrackInfo / NowSong / MusicCore`，不准出现 `YD*` 符号，也不准 `import CodaCore`。用 ChiYin scheme 能编译过，就说明守住了边界。

### 规矩
- `@AppStorage` 键名、bundle id 不改；版本号只在 project.yml 的 settingGroups 里改一处。
- 测试脚本里写死的路径跟着文件走；搬文件后跑一遍 `scripts/test-*.sh`，避免假失败。
