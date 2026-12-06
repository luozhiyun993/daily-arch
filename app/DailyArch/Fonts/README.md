# 字体

把字体文件（.ttf / .otf）放进这个文件夹，重新运行 `xcodegen` 后它们会被打包进 App，启动时自动注册。

App 按字体家族名查找，找不到就用系统字体代替：

| 用途 | 家族名 | 找不到时 |
|---|---|---|
| 英文学习内容 | `JetBrains Mono NL`（不带连字的版本） | 系统等宽字体（SF Mono） |
| 标题 | `Newsreader` | 系统衬线字体（New York） |

两款都是 SIL Open Font License，可以随 App 分发。

已经放进来的：JetBrains Mono NL 2.304 的四个字重，和 Newsreader 的可变字体。许可证在旁边的两个 OFL 文件里。
