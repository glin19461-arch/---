# 青云镇 · 第十三张船票

![青云镇 · 第十三张船票，夜色里的乌篷船和编号 013 的渡票](docs/cover.jpg)

**渡船限乘十二人，母亲寄来的旧票却印着 013。票号能证明船上有十三个人吗？**

六年前，船工许川在汛夜遇难。明晚，青溪渡口就要给这场事故立一块展牌。你带着母亲的信回到小镇，第一件要查的事，却是许川那晚有没有吃完半碗面。

[下载 Godot 工程 ZIP](https://github.com/glin19461-arch/---/archive/refs/heads/main.zip) · [运行说明与按键](运行说明.md) · [调查场景](scenes/Investigation.tscn)

## 开始调查

1. 下载并解压工程，使用 **Godot 4.7.2 标准版**打开根目录的 `project.godot`。
2. 等待资源导入完成，按 **F5**。Windows 用户也可以在安装引擎后双击 `启动青云镇.cmd`。
3. 选择「新的调查」，读完家书后，翻到船票背面，再对照展牌校样。

**主线和所有结局均可离线完成**，无需配置密钥。联机闲聊默认关闭，主动开启并发送后可能产生服务商费用。闲聊不能解锁证据，也不能代替证人授权。

## 两日四幕

| 沿街走访 | 雨夜听证 |
| --- | --- |
| ![与小满一起穿过镇上的街道](docs/town.png) | ![对照茶馆巡更簿，辨认木梆、短哨与渡铃](docs/watch.png) |
| 跟小满去面馆，翻送餐簿，核对时间和地点。 | 听木梆、短哨和渡铃，按时刻还原渡船的往返顺序。 |

- **查物证**　旋转票箱样卡，叠合两张票，检查缺口。拼好骑缝章后，还要核对流水号。
- **访街坊**　在八处地点走访十位居民，比较亲闻和转述。三条支线记录你与街坊的约定。
- **做决定**　当众追问和私下交谈会得到不同回应。揭幕前，除了确定事实，还要决定哪些话可以公开。故事有三个结局。

| 移动 | 互动 | 查看材料 | 推进调查 |
| --- | --- | --- | --- |
| WASD / 方向键，Shift 加速 | F 或点击 | Tab 手账，M 地图，V 街坊 | R 追查，T 切换时段 |

遇到小字时按 **F2** 放大正文。按 **Esc** 返回或手动存档。揭幕前会额外保存一份进度，方便回看不同选择。

## 工程导航

项目使用 Godot 2D 和 GDScript，基准画面为 1280 × 720。

| 入口 | 职责 |
| --- | --- |
| [MainMenu](scenes/MainMenu.tscn) · [CaseStage](src/presentation/ferry/CaseStage.gd) | 进入游戏、地图移动、交互与场景切换 |
| [FerryCase](src/world/FerryCase.gd) · [FerryInquiry](src/world/FerryInquiry.gd) | 案卷、证据依赖、复原顺序、存档与结局 |
| [FerryLife](src/world/FerryLife.gd) · [FerryNeighbours](src/agents/FerryNeighbours.gd) | 居民对话、消息来源、约定与支线 |
| [FerryChat](src/agents/FerryChat.gd) | 可选闲聊、请求限额与离线回答 |
| [assets](assets) · [config](config) | 角色、建筑、地块、场景图、声音与配置 |

### 验证与导出

在解压后的干净副本中执行以下命令。将 `godot` 换成本机的 Godot 4.7.2 可执行文件路径。按顺序运行，闲聊测试使用内置模拟服务。

```sh
godot --headless --path . --import
godot --headless --path . --script res://tests/verify_ferry.gd
godot --headless --path . --script res://tests/verify_inquiry.gd
godot --headless --path . --script res://tests/verify_life.gd
godot --headless --path . --script res://tests/verify_ferrychat.gd
godot --headless --path . --script res://tests/verify_finish.gd
```

Windows 单文件导出需要匹配版本的导出模板。在「项目 → 导出」中选择 **Windows Desktop** 预设，导出到工程目录外。预设已启用 x86-64 和内嵌 PCK，并使用 [渡票图标](ferry.ico)。仓库只提供工程源码，不含引擎及预编译程序。

### 制作与素材

青云镇项目组负责原作与世界设定，项目组与 Codex 共同完成故事设计和开发。场景插画结合了生成式美术和项目自有素材。部分地块和基础角色素材的来源见[素材说明](docs/assets.md)。
