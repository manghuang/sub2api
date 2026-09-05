# Codex Sub2API 配置指南

本文档说明如何在 Windows 设备上使用远程脚本，将 Codex 配置为通过本地 Sub2API 兼容地址访问模型。
脚本会先备份旧文件，然后直接替换配置文件。

## 使用条件

- Windows PowerShell 5.1 或 PowerShell 7+
- 已经运行的 Sub2API 兼容服务
- 服务地址，例如 `http://127.0.0.1:8080`
- `experimental_bearer_token` 的值

令牌不会写入脚本或仓库。执行脚本时，如果没有通过其他方式提供，脚本会要求交互输入令牌。

## 推荐方式：远程下载并执行

打开 PowerShell，执行以下命令：

~~~powershell
$script = Join-Path $env:TEMP 'configure-codex-sub2api.ps1'
Invoke-WebRequest `
  -Uri 'https://raw.githubusercontent.com/manghuang/sub2api/main/configure-codex-sub2api.ps1' `
  -OutFile $script
powershell.exe -ExecutionPolicy Bypass -File $script -BaseUrl 'http://127.0.0.1:8080'
~~~

执行后，脚本会要求输入 `experimental_bearer_token`。如果也希望交互输入地址，可以省略 `-BaseUrl`：

~~~powershell
powershell.exe -ExecutionPolicy Bypass -File $script
~~~

建议给 `-BaseUrl` 传入普通 URL。脚本也能识别类似 `[http://127.0.0.1:8080](http://127.0.0.1:8080)` 的 Markdown 链接，并自动提取真实地址。

## 脚本执行内容

1. 解析 Codex 目录为绝对路径。设置了 `CODEX_HOME` 时使用该目录，否则使用 `%USERPROFILE%\.codex`。
2. 如果脚本目录中没有模型目录文件，则从当前 Fork 下载 `codex-models-minimal.json`。
3. 备份已有的 `config.toml` 和 `codex-models.json`。
4. 直接替换这两个文件，不保留旧配置中的其他设置。
5. 输出地址、配置文件绝对路径、模型目录来源、默认模型和备份目录。

默认模型为 `gpt-5.5`。当前精简模型目录包含：

- `gpt-5.4`
- `gpt-5.5`
- `gpt-5.6-luna`
- `gpt-5.6-sol`
- `gpt-5.6-terra`
- `gpt-6-astra`

## 备份位置

默认备份目录为：

~~~text
%USERPROFILE%\.codex\backup-sub2api-YYYYMMDD-HHMMSS
~~~

如果设置了 `CODEX_HOME`，备份目录会位于该目录下。脚本没有旧配置文件时，不会创建备份目录。

## 常用参数

~~~powershell
powershell.exe -ExecutionPolicy Bypass -File $script `
  -BaseUrl 'http://127.0.0.1:8080' `
  -DefaultModel 'gpt-5.5' `
  -CodexHome 'C:\Users\Example\.codex'
~~~

参数说明：

- `-BaseUrl`：Sub2API 服务地址；省略时交互输入。
- `-DefaultModel`：默认模型，必须存在于模型目录的 `slug` 中。
- `-ModelsFile`：指定本地模型目录文件。
- `-CatalogUrl`：指定远程模型目录地址。
- `-CodexHome`：指定 Codex 配置目录；省略时使用 `CODEX_HOME` 或 `%USERPROFILE%\.codex`。

## 使用本地模型目录

如果设备无法直接访问 GitHub，可以先下载模型目录，再通过 `-ModelsFile` 使用：

~~~powershell
$catalog = Join-Path $env:TEMP 'codex-models-minimal.json'
Invoke-WebRequest `
  -Uri 'https://raw.githubusercontent.com/manghuang/sub2api/main/codex-models-minimal.json' `
  -OutFile $catalog
powershell.exe -ExecutionPolicy Bypass -File $script `
  -BaseUrl 'http://127.0.0.1:8080' `
  -ModelsFile $catalog
~~~

## 检查配置结果

脚本完成后，可以使用以下命令检查生成的文件：

~~~powershell
$codexHome = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $env:USERPROFILE '.codex' }
Get-Content (Join-Path $codexHome 'config.toml')
(Get-Content (Join-Path $codexHome 'codex-models.json') -Raw | ConvertFrom-Json).models.slug
~~~

应当看到绝对路径形式的 `model_catalog_json`、配置后的 `base_url`，以及精简后的模型列表。修改完成后，请完全退出 Codex 再重新启动。

## 常见问题

### 执行策略错误

使用命令中的 `-ExecutionPolicy Bypass`。它只对当前 PowerShell 进程生效，不会永久修改系统执行策略。

### 模型目录下载失败

检查设备是否可以访问 GitHub Raw 文件，或者手动下载 JSON 文件后使用 `-ModelsFile`。

### 默认模型不在目录中

`-DefaultModel` 必须与模型目录中的 `slug` 完全一致。可以使用上面列出的模型，或者通过 `-ModelsFile` 指定兼容目录。

### 恢复旧配置

从最新的 `backup-sub2api-*` 目录中，将需要恢复的文件复制回 Codex 目录，然后重新启动 Codex。

## 远程文件

- 配置脚本：https://raw.githubusercontent.com/manghuang/sub2api/main/configure-codex-sub2api.ps1
- 模型目录：https://raw.githubusercontent.com/manghuang/sub2api/main/codex-models-minimal.json
