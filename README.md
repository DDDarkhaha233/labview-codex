# LabVIEW × Codex 开发规范

给用 Codex 制作、修改和检查 LabVIEW VI 的开发者。覆盖组件查找、端子核对、前面板与程序框图布局、保存后的检查和样例验收。中文课程实验可参考 [BPSK 分步示例](.codex/vi_design.md)。

## 在项目里使用

1. 将 [AGENTS.md](AGENTS.md) 和整个 `.codex` 目录放到 LabVIEW 项目根目录。已有同名文件时，合并两段 LabVIEW 规则并保留原项目约定。将 `/.codex/labview_vi_index.md` 加入项目的 `.gitignore`。
2. 在项目目录中打开 Codex。提供目标 VI、LabVIEW 版本和运行平台、输入输出及验收样例。只阅读规范无需安装工具。
3. 需要自动查库、生成和运行 VI 时，配置提供 `lvai_*` 工具的 LabVIEW MCP 服务。复核布局时还可配合 `pylv_extract`。组件可用性和工具包依赖以目标机器为准。

## 生成本地索引

在 Windows 的 PowerShell 7 中进入项目根目录。只有一个 LabVIEW 安装路径正在运行时，可直接执行下列命令。

```powershell
pwsh -NoProfile -File .\.codex\build_vi_index.ps1
```

未启动 LabVIEW 或同时运行多个版本时，追加 `-InstallRoot` 并指定包含 `LabVIEW.exe` 的目录。工具包更新后重新生成索引。索引记录本机安装路径，仅供本地检索。

## 复核程序框图

按 [框图与前面板设计规范](.codex/vi_design.md) 导出已保存 VI 的 AIXML。在项目根目录运行以下命令，将文件路径替换为实际导出路径。

```powershell
pwsh -NoProfile -File .\.codex\review_vi.ps1 -AixmlPath .\review.xml
```

加入 `-BundleDirectory` 并指定同一版 VI 的提取目录，可查看顶层指示器与驱动节点的水平间距。仍需查看实际框图，并对照样例核实运行结果。

## 示例任务

> 在 Windows 桌面版 LabVIEW 2026 Q3 中新建 Mean_Demo.vi。输入为一维 DBL 数组 X，输出均值和错误信息。请先核实 Mean 的 DBL 实例和端子。用 [1, 2, 3, 4] 和 [-7] 验收，预期均值分别为 2.5 和 -7。保存后检查框图、类型和可执行状态，列出实测结果与未验证项。
