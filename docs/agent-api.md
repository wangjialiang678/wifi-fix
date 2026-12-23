# Agent integration · 本地接口 v1

Agent、快捷指令或其他宿主可以直接运行单文件命令。请使用自己确认过的可执行文件路径。不要解析中文提示、系统日志或窗口标题。

```sh
./wifi-fix --version
./wifi-fix --events-json --diagnose
```

单文件版支持 `./wifi-fix --print-script`，只输出内嵌的脚本和快照读取代码。查看后在仓库内修改源码并运行 `make test-cli`，使用构建出的 `build/cli/wifi-fix`。导出的文本不包含 Swift 通道，无法单独替代这个可执行文件。

已安装菜单栏应用的用户也可以直接使用应用内的命令。

```sh
tool="$HOME/Applications/Wi-Fi Fix.app/Contents/Resources/bin/wifi-fix"
[ -x "$tool" ] || tool="/Applications/Wi-Fi Fix.app/Contents/Resources/bin/wifi-fix"
"$tool" --version
"$tool" --events-json --diagnose
```

上面的诊断会发起网络探测，不弹网页、不改系统配置。若用户明确要打开认证页面，运行 `"$tool" --events-json`。传递参数数组，不拼接用户输入，不自动升级到 `--repair`。同一用户一项任务，遇到 busy 返回已有界面。停止时向启动的 CLI 进程发送 SIGTERM，等待其收尾；不要强杀。

每行一个 JSON 对象。以下是合成示例。

```json
{"version":1,"run_id":"example-1","code":"checking","elapsed":0}
{"version":1,"run_id":"example-1","code":"finished","elapsed":8,"app_version":"2.0.0-beta.1","method":"none","probes":3,"exit_code":0,"page":"none","access":"verified","restore":"none","proxy_verify":"none","result":"internet-already-open"}
```

1. 只消费 stdout，stderr 单独读取。按 version 和 run_id 分组。忽略新字段与未知阶段，不能把它们当作成功。
2. 收到 finished 后还要等进程退出，核对 exit_code。缺终态、流截断或状态冲突时回报未确认。
3. 联网成功要求正常检查退出 0 且 access 为 verified。诊断时 portal-found 只说明检查发现入口。page 为 loaded 也不能代替实际放行。
4. 恢复时分别处理 restore 与 proxy_verify。不要把 completed 当作 matched。不要读取网络快照、拷贝认证参数或自动上传本地日志。
5. 消费端建议测试错误输入、取消、超时、切网、并发、无入口和未知事件。参考 [原生状态处理](../apps/macos/Progress.swift) 与 [合成回放](../tests/test_progress.swift)。

## 源码入口

- `bin/wifi-fix` 负责探测次序、页面识别、事件和网络事务。新增跳转规则应先加离线用例。
- `cli/` 负责把脚本和原生通道打包为一个可执行文件。保留原进程号以便取消任务，不读取旁边的脚本。
- `native/` 是单文件命令与应用共用的原生 Wi-Fi 通道与认证窗口。普通界面不接受任意命令或 URL。
- `bin/wifi_transport.py` 是独立运行源码时的兼容后端，供开发者做交叉检查。不存在静默降级到系统代理的路径。
- 安装应用后更新应用包即可同步其内部命令。修改源码需重新 `make app` 并更新安装副本。在仓库内运行 `make all` 需要 Python 及 Swift 编译工具。
