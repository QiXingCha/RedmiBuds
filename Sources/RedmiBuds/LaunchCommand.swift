/// Resolve offline requests before creating NSApplication or any Bluetooth
/// objects. A missing path or a debug option in a release build must not
/// silently start the normal menu bar application.
enum LaunchCommand: Equatable {
    case run, help, checkResources, invalid
    #if DEBUG
    enum Check: String {
        case focus = "--check-panel-focus", toggle = "--check-panel-toggle"
        case motion = "--check-motion", product = "--check-product", volume = "--check-volume"
    }
    enum Scene: String {
        case cards = "--render", panels = "--render-panels"
        case controls = "--render-controls", animation = "--render-animation"
    }
    case check(Check)
    case render(Scene, String)
    #endif

    init(_ arguments: [String]) {
        if arguments == ["--help"] || arguments == ["-h"] { self = .help; return }
        if arguments == ["--check-resources"] { self = .checkResources; return }
        #if DEBUG
        if arguments.count == 1, let check = Check(rawValue: arguments[0]) {
            self = .check(check)
            return
        }
        if arguments.count == 2, let scene = Scene(rawValue: arguments[0]),
           !arguments[1].isEmpty, !arguments[1].hasPrefix("-") {
            self = .render(scene, arguments[1])
            return
        }
        #endif
        // macOS and Xcode can supply single-dash preferences and their values.
        let valid = arguments.allSatisfy {
            (!$0.hasPrefix("--") && $0 != "-h") || $0 == "--diagnose" || $0 == "--preview"
        }
        self = valid ? .run : .invalid
    }

    static var usage: String {
        let common = """
        RedmiBuds [--diagnose] [--preview]   启动菜单栏和蓝牙监听，可选诊断输出和动画预览
        RedmiBuds --check-resources         离线检查静态图和 Metal 源文件
        RedmiBuds --help                    显示帮助
        """
        #if DEBUG
        return common + "\n" + """
        RedmiBuds --render / --render-panels / --render-controls / --render-animation  输出目录
        RedmiBuds --check-panel-focus / --check-panel-toggle / --check-motion / --check-product / --check-volume
        每次选择一个调试命令，离线运行。
        """
        #else
        return common
        #endif
    }
}
