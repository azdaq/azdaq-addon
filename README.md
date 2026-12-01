# AZDAQ 插件（v0.4.1）

记录拍卖行全量扫描的物价，供 AZDAQ 网站使用。**只记价格和数量，不记卖家名。**

- 不自己抢扫描：Auctionator、DungeonsForever 或 `/azdaq scan` 发起的全量扫描完成后，自动读取同一份扫描结果
- 判断拍卖行：打开拍卖行时看拍卖师的阵营；藏宝海湾、加基森、永望镇的地精拍卖师没有阵营 → **中立**
- 保留最近 12 份扫描（可改），每个物品保留最便宜的 8 档价格
- 数据在 `/reload` 或下线时写入 `WTF/Account/<账号>/SavedVariables/AZDAQ.lua`，用 `azdaq-import` 导入
- 拍卖行窗口里、搜索栏左边（收藏星标旁）有 **“艾斯达克同步”** 按钮：点一下扫描 → 读取中 xx% → **“重载以上传”**（点一下等于 `/reload`）→ 冷却 mm:ss 倒计时 → 再次可用

## 安装

1. 解压 `dist/AZDAQ-0.4.1.zip`（或直接复制 `AZDAQ` 文件夹）
2. 放到 `World of Warcraft/_forever_/Interface/AddOns/AZDAQ/`
   （最终要有 `.../AddOns/AZDAQ/AZDAQ.toc` 和 `.../AddOns/AZDAQ/Core.lua`）
3. 进游戏前在角色选择界面点“插件”，确认 **AZDAQ** 已勾选
   - 如果显示“版本过期”，勾选“加载过期的插件”。`AZDAQ.toc` 里的 `## Interface: 16001` 是按 Forever 客户端推测的版本号，你可以在游戏里输入 `/dump select(4, GetBuildInfo())` 看实际版本号，告诉我后我来改

## 游戏内测试清单

在聊天框里依次做，每一步把 **AZDAQ 的提示原文** 记下来（截图也行）：

| # | 操作 | 期望看到 |
|---|---|---|
| 1 | 登录后输入 `/azdaq` | `v0.1.0 · 已保存 0/12 份扫描 · 市场 forever:5:xxx`（记下市场这一串） |
| 2 | 去主城打开拍卖行，输入 `/azdaq` | 多一行 `当前拍卖行：部落（auctioneer）` 或联盟 |
| 3 | 用 Auctionator 或 DungeonsForever 做一次全量扫描 | 几秒后：`已记录部落拍卖行 X 种物品（Y 条挂单）……` |
| 4 | 再输入 `/azdaq scan`（不用等也可以试） | 冷却中：没反应或提示冷却；冷却结束：几秒后同样的“已记录” |
| 5 | （可选）去藏宝海湾 / 加基森打开拍卖行，`/azdaq` | `当前拍卖行：中立（auctioneer has no faction）` |
| 6 | 输入 `/reload` | 无报错 |
| 7 | 找到 `WTF/Account/<账号>/SavedVariables/AZDAQ.lua` | 文件存在，里面有 `AZDAQ_DB = {` |

**如果出现红色 Lua 报错**：截图或复制错误内容发给我（建议安装 BugSack + BugGrabber 插件，能完整记录报错）。

## 把结果交给我

把这三个文件复制到这台 Mac 上（同一个 `SavedVariables` 文件夹里），告诉我路径：

- `AZDAQ.lua`（我们的插件）
- `DungeonsForeverProf.lua`、`Auctionator.lua`（用来顺便验证另外两种格式）

我会先 `-dry-run` 解析，不会上传任何东西。

## 开发

```bash
lua addon/tests/run.lua                         # 用模拟的 WoW API 跑插件测试
lua addon/tests/run.lua path/to/AZDAQ.lua       # 同时生成一份游戏格式的存档，给 azdaq-import 测试用
```

插件代码按 WoW 的 Lua 5.1 写（不用 `goto`、`//`、位运算），本机 Lua 5.4 只用来跑测试。
