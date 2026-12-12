#!/bin/bash
# 设置 Tab：五个分类都接上、AppStorage 键名一个不改（用户手机上的设置不丢）、
# 已砍掉的东西（日文注音 / 钛灰滚轮 / 我的页外观块 / 融合设计稿假数据页）不回来。
set -uo pipefail
cd "$(dirname "$0")/.."
fail=0; n=0
need() { if grep -qF -- "$2" "$1"; then n=$((n+1)); else echo "✗ $1 缺少：$2"; fail=1; fi; }
gone() { if grep -rqF --include=*.swift -- "$1" App; then echo "✗ 不该再出现：$1"; grep -rnF --include=*.swift -- "$1" App | head -3; fail=1; else n=$((n+1)); fi; }

# Tab 与分类
need App/MusicPanel.swift 'settings = "设置"'
need Cores/YinDuo/YinDuoPanel.swift 'case .settings: AggSettingsPage(onOpen: onPalette)'
for c in play downloads pond lyrics; do need App/Settings/SettingsCategory.swift "case .$c:"; done
for c in play pond lyrics; do need App/PondPicker.swift ".settingsCategory(.$c, shown: shown)"; done
need App/MusicDock.swift 'CoreSlots.downloadsPage(player: player'
need App/MusicDock.swift 'settingsNav.category?.title'

# 键名不变
# 极简设置：只留一键开关，键名不变
for k in '"lyricTrans"' 'CoverSink.storageKey' 'PondSFX.enabledKey' 'PondBeat.enabledKey' 'CrossfadeChoice.storageKey'; do
  need App/PondPicker.swift "@AppStorage($k)"
done
need App/PondPicker.swift 'PlayQueueEntryRow(player: player)'
need App/PondPicker.swift 'Toggle("显示翻译", isOn: $lyricTrans)'
need App/PondPicker.swift 'Section("池中的鱼")'
need Cores/YinDuo/YinDuoQueuePage.swift 'playQueueDownloadAll'
need Cores/YinDuo/YinDuoQueuePage.swift 'downloadIcon(s)'
need App/Settings/YinDuoServices.swift 'd.set(true, forKey: "warmCache")'
need Cores/YinDuo/WarmCache.swift 'static let enabledKey = "warmCache"'
need App/PondPicker.swift 'LyricMode.simple'
need App/Settings/YinDuoServices.swift 'migrate.simpleLyricMode.v1'
for s in 'WarmCacheSettingRows' 'Slider(' 'DatePicker(' 'PondSFXSoundRows' 'LyricTemplates.all' '"衬底"' '"字色取自封面"'; do
  grep -qF -- "$s" App/PondPicker.swift && { echo "✗ 设置里不该再有：$s"; fail=1; } || n=$((n+1))
done

# 我的页：音乐平台每次默认收起（不记忆），一家没登录强制展开；外观块搬走
need Cores/YinDuo/Aggregate/AggMinePage.swift '@State private var accountsOpen'
need Cores/YinDuo/Aggregate/AggMinePage.swift 'accountsOpen || loggedCount == 0'
if grep -qE 'aggMineAccountsOpen|鱼池与歌词样式|downloadsEntry|onPalette' Cores/YinDuo/Aggregate/AggMinePage.swift; then
  echo "✗ 我的页还留着外观块 / 记忆展开"; fail=1; else n=$((n+1)); fi

# 已砍掉的
for s in JaNoteMode jaRuby jaRomaji LyricJapanese RollerMaterial drawRoller RollerMaterialRow FusionStore FusionSettingsSheet 'Picker("封面样式"' 'lidBacking' 'lidGlass' 'lidSurface' 'LidSurface' 'CoverBlur'; do gone "$s"; done
[ ! -e App/LyricJaNote.swift ] && [ ! -e App/FusionMock.swift ] && [ ! -e App/SettingsPages.swift ] && n=$((n+1)) || { echo "✗ 旧文件还在"; fail=1; }

# 关于页：源码 + 我们的其他 App（四个 GitHub 链接 + 官网）
need App/Settings/SettingsCategory.swift 'otherApps'
need App/Settings/YinDuoServices.swift 'https://github.com/81199000/YinDuo'
for r in DouDuo GuoDuo GuoDuo-TV OneDuo; do need App/Settings/YinDuoServices.swift "https://github.com/81199000/$r\""; done
need App/Settings/YinDuoServices.swift 'https://oneduo.app'
for i in douduo guoduo oneduo; do [ -f App/Assets.xcassets/OtherApp-$i.imageset/$i.png ] && n=$((n+1)) || { echo "✗ 缺图标 OtherApp-$i"; fail=1; }; done

[ $fail = 0 ] && echo "设置 Tab：$n 项通过" || exit 1
