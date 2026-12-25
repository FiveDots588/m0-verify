RustAgent 被控端交付包（Windows x64）
======================================

内容
  RustAgent.exe   单文件被控端：无界面、无接受框、随服务自启
  custom.txt      app-name = RustAgent，决定配置/日志目录、服务名、IPC 管道名，请勿修改
  install.ps1     安装脚本（需要管理员）
  uninstall.ps1   卸载脚本（需要管理员）

安装（目标机）
  1. 把整个文件夹拷到目标机，例如 C:\temp\RustAgent
  2. 管理员 PowerShell 里 cd C:\temp\RustAgent
  3. 执行（把三个值换成控制端给的）：
       .\install.ps1 -Server 192.168.1.10 -Key <公钥> -Password <连接密码>
     如果提示脚本被禁止执行，用：
       powershell -ExecutionPolicy Bypass -File .\install.ps1 -Server 192.168.1.10 -Key <公钥> -Password <连接密码>
  4. 脚本最后打印 ID，把 ID 发给控制端；控制端用它发起连接，密码是上一步的 -Password
  5. 需要走中继（不同网段/跨公网）时，-Server 填控制端的公网地址或域名

安装做了什么
  * 复制 RustAgent.exe 与 custom.txt 到 C:\Program Files\RustAgent\
  * 写 HKLM\SOFTWARE\RustAgent\InstallState\RustAgent 的 InstallLocation（不写"添加/删除程序"条目）
  * 写配置 %APPDATA%\RustAgent\config\RustAgent2.toml 与 SYSTEM 的 systemprofile 下同名文件
  * sc create RustAgent -> sc start -> --password（顺序不能反，服务没起来时 --password 静默失败）
  * 不写防火墙规则：被控端只主动连服务器，不需要入站端口

自检
  Get-Service RustAgent
  Get-Process RustAgent | Select-Object Id, SessionId, MainWindowHandle   # MainWindowHandle 应全为 0
  & 'C:\Program Files\RustAgent\RustAgent.exe' --get-id
  Get-Content "$env:APPDATA\RustAgent\config\RustAgent2.toml"              # 里面应有 [options] 与服务器地址

卸载
  管理员 PowerShell：.\uninstall.ps1

注意
  * 目标机如果装过官方 RustDesk，两者可以共存（目录、服务、配置都按名字隔离），
    但建议先用官方客户端连官方服务器确认网络正常，再装本包。
  * 换 Windows 用户登录后，新用户的 %APPDATA%\RustAgent 不存在，服务仍在跑；
    如需在新用户会话里也能被连，需要为新用户再写一份配置。
