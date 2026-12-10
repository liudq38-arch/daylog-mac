# daylog-mac

在 Mac 上自动记录一天的小工具：快捷键一键打点（喝水、接水、上厕所、三餐、下午茶、午睡、站立，还有拉伸、运动、咖啡、零食、吃药、开会、看书，⌥~ 快速选择），按时提醒喝水、上厕所、站立、吃饭和吃药，自动记录在用的应用和窗口、定时截图，每晚由 Claude 整理成一篇当天小结，留出写日记和复盘的位置，并生成一张可视化的网页（一天 144 格，每格 10 分钟，点格子看当时的截图）。

- 基于 [Hammerspoon](https://www.hammerspoon.org/)（Lua），统计脚本只用 Python 标准库。
- 数据全部存在本机（`~/.daylog/`），截图默认保留 7 天。
- 微信、QQ 在前台时不截图、不记窗口标题。

## 快速开始

```bash
brew install --cask hammerspoon
```

```bash
git clone https://github.com/liudq38-arch/daylog-mac.git
```

```bash
cd daylog-mac && ./install.sh
```

然后按 [docs/实施方案.md](docs/实施方案.md) 打开系统权限、建好每晚的小结任务。

## 文档

- [实施方案](docs/实施方案.md)：在一台新 Mac 上从零装好、验证、按习惯修改设置、常见问题。
- [使用说明](docs/使用说明.md)：快捷键、提醒、截图和每晚小结的全部规则。

## 目录结构

```
hammerspoon/
  init.lua.example          # ~/.hammerspoon/init.lua 需要的两行
  daylog/
    config.lua              # 所有可调的设置
    core.lua                # 纯逻辑（计数、撤销、提醒时机、午睡）
    store.lua               # 读写 ~/.daylog 里的 JSONL
    ui.lua                  # 菜单栏、快捷键
    tracker.lua             # 应用/窗口、离开、截图
    reminders.lua           # 提醒
    tests/                  # Lua 测试（run.sh 运行）
    tools/
      daystats.py           # 一天的统计 → JSON
      test_daystats.py
      nightly_summary_prompt.md   # 每晚小结任务的指令
      dayview.py                  # 把一天画成网页
install.sh                  # 安装到 ~/.hammerspoon/daylog
docs/
```
