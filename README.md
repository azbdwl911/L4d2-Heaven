# L4D2Hacker-HeavenLua 🎮

> Bilibili：一只小微凉的仓库存放地。
> 主要用于个人资源备份与分享，并非专业开发项目。

本仓库存放《求生之路2》（Left 4 Dead 2）相关 Lua 脚本、汉化 DLL、配置及工具。大部分 Lua 面向 Heaven 的运行环境。

## 快速导航

| 内容 | 目录 | 数量 |
| --- | --- | --- |
| Lua 脚本 | [scripts/](scripts/) | 8 |
| 历史脚本（保留参考） | [scripts/老脚本参考用/](scripts/%E8%80%81%E8%84%9A%E6%9C%AC%E5%8F%82%E8%80%83%E7%94%A8/) | 11 |
| 汉化 DLL | [binaries/](binaries/) | 7 |
| PowerShell 工具 | [tools/powershell/](tools/powershell/) | 2 |
| MOD 工具压缩包 | [tools/mods/](tools/mods/) | 2 |
| 配置 | [configs/](configs/) | 1 |
| 说明截图 | [docs/images/](docs/images/) | 1 |

全部文件及新旧路径见 **[资源索引](docs/%E8%B5%84%E6%BA%90%E7%B4%A2%E5%BC%95.md)**。

## 目录结构

```text
L4d2-Heaven/
├── README.md                 # 首页与使用说明
├── .gitignore                # 系统杂项、编辑器临时文件
├── scripts/                  # Lua 脚本
│   └── 老脚本参考用/          # 历史版本与参考脚本
├── binaries/                 # 汉化 DLL
├── configs/                  # 配置文件
├── tools/
│   ├── powershell/           # PowerShell 脚本
│   └── mods/                 # MOD 工具压缩包
└── docs/
    ├── 资源索引.md           # 完整清单与原路径对照
    └── images/               # 说明截图
```

## Lua 脚本一览

说明依据文件名与源码注释整理，不代表已验证游戏内兼容性。

| 文件 | 内容概览 |
| --- | --- |
| [FMC-Anticheat-aimbot8.5.lua](scripts/FMC-Anticheat-aimbot8.5.lua) | 自瞄、自动推搡、无下坠保护、快速近战、网络监控等整合功能 |
| [FMC-TeGan-aimbot.lua](scripts/FMC-TeGan-aimbot.lua) | Tank 与感染者相关瞄准功能 |
| [FMC-bhop.lua](scripts/FMC-bhop.lua) | 连跳与空中转向 |
| [Heaven-lua By一只小微凉Lite版本.lua](scripts/Heaven-lua%20By%E4%B8%80%E5%8F%AA%E5%B0%8F%E5%BE%AE%E5%87%89Lite%E7%89%88%E6%9C%AC.lua) | 防猴、AWP 速射与快捷发言的精简版 |
| [Heaven-Pitch AA.lua](scripts/Heaven-Pitch%20AA.lua) | Pitch 角度设置 |
| [Heaven娱乐-自动砍冲锋牛FIXbyFMC.lua](scripts/Heaven%E5%A8%B1%E4%B9%90-%E8%87%AA%E5%8A%A8%E7%A0%8D%E5%86%B2%E9%94%8B%E7%89%9BFIXbyFMC.lua) | 自动近战 Charger |
| [antijockarreglaoxd.lua](scripts/antijockarreglaoxd.lua) | Anti-Jockey 脚本 |
| [chargerline.lua](scripts/chargerline.lua) | Charger 相关脚本 |

## 使用方法

1. 按分类目录或[完整资源索引](docs/%E8%B5%84%E6%BA%90%E7%B4%A2%E5%BC%95.md)查找文件。
2. Lua 依赖对应加载器提供的 API，请按所用加载器的说明加载；不是直接放入游戏 `scripts` 目录就一定可以运行。历史版本仅保留参考。
3. DLL 通过对应工具或加载器使用，配置文件放入其使用程序要求的位置。不同 DLL、脚本及游戏版本的兼容性需要分别确认。
4. PowerShell 与 MOD 工具分别位于 `tools/powershell/`、`tools/mods/`。压缩包内原文件和说明保持不变，使用前查看对应说明。
5. **仓库分类目录不等于游戏安装目录结构。** 更多用法可参考源码注释、压缩包内说明或 Bilibili 相关教程。

## 后续存放约定

- 新资源按类型进入对应目录，不再堆在根目录。
- 保留原文件名与版本信息；旧脚本放入 `scripts/老脚本参考用/`，不随意覆盖或删除。
- 新增、移动资源时同步更新[资源索引](docs/%E8%B5%84%E6%BA%90%E7%B4%A2%E5%BC%95.md)。`.gitignore` 不忽略 DLL、ZIP 或配置等仓库资源。
- 本次仅调整目录、导航文档及忽略规则，原有资源文件的名称、内容均未修改。

## ⚠️ 免责声明 (Disclaimer)

1. **本仓库所有资源仅供个人学习、交流和技术研究使用，严禁用于任何商业用途。**
2. 如果本仓库内容侵犯了您的权益，请联系我删除。

---

*如果觉得本仓库对你有帮助，欢迎点个 Star ⭐！*
