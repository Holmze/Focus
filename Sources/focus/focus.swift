import SwiftUI
import AppKit

extension Int {
    var doubleValue: Double {
        get { Double(self) }
        set { self = Int(newValue) }
    }
}

// 自定义 tooltip 修饰符，支持 macOS 13
struct TooltipModifier: ViewModifier {
    let tooltip: String
    
    func body(content: Content) -> some View {
        content
            .background(TooltipView(tooltip: tooltip))
    }
}

private struct TooltipView: NSViewRepresentable {
    let tooltip: String
    
    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        view.toolTip = tooltip
        return view
    }
    
    func updateNSView(_ nsView: NSView, context: Context) {
        nsView.toolTip = tooltip
    }
}

// 为所有 View 添加 tooltip 扩展
public extension View {
    func tooltip(_ tooltip: String) -> some View {
        self.modifier(TooltipModifier(tooltip: tooltip))
    }
}

// 自定义模运算运算符
infix operator %%: MultiplicationPrecedence

extension Double {
    static func %%(_ lhs: Double, _ rhs: Double) -> Double {
        let quotient = Int(lhs / rhs)
        return lhs - (Double(quotient) * rhs)
    }
}

// 可调节圆环滑块组件
struct CircularSlider: View {
    @Binding var value: Int
    let minValue: Int
    let maxValue: Int
    let lineWidth: CGFloat = 15
    let size: CGFloat = 150
    
    @GestureState private var dragAngle: Angle = .zero
    private var totalRange: Int { maxValue - minValue }
    
    var body: some View {
        VStack {
            ZStack {
                Circle()
                    .stroke(Color.gray.opacity(0.3), lineWidth: lineWidth)
                    .frame(width: size, height: size)
                
                Circle()
                    .trim(from: 0.0, to: CGFloat((value - minValue)) / CGFloat(totalRange))
                    .stroke(Color.blue, lineWidth: lineWidth)
                    .rotationEffect(.degrees(-90))
                    .frame(width: size, height: size)
                
                Circle()
                    .frame(width: 20, height: 20)
                    .foregroundColor(.blue)
                    .offset(y: -size / 2)
                    .rotationEffect(Angle(degrees: Double(value - minValue) / Double(totalRange) * 360.0) + dragAngle)
                    .gesture(
                            RotationGesture()
                                .updating($dragAngle) { value, state, _ in
                                    state = value
                                 }
                                 .onEnded { angle in
                                    let currentRotation = Double(value - minValue) / Double(totalRange) * 360.0
                                    let newRotation = (currentRotation + angle.degrees + 360) %% 360
                                     let newValue = Int((newRotation / 360) * CGFloat(totalRange)) + minValue
                                     self.value = max(min(newValue, maxValue), minValue)
                                }
                        )
                        .animation(.linear, value: value)
            }
            
            Text("\(value) Minutes")
                .font(.headline)
        }
    }
}

// 全局计时器实例
let sharedTimer = PomodoroTimer()

@main
struct FocusApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    
    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
    static var shared: AppDelegate?
    var statusItem: NSStatusItem?
    var appPopover: NSPopover?
    var timerUpdateTask: Task<Void, Never>?
    
    @MainActor func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        // 设置应用为仅菜单栏应用
        NSApplication.shared.setActivationPolicy(.accessory)
        
        // 创建状态栏项
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        
        // 设置状态栏图标和标题
        if let button = statusItem?.button {
            button.title = sharedTimer.formattedTime
            button.action = #selector(togglePopover)
        }
        
        // 创建弹出窗口
        appPopover = NSPopover()
        appPopover?.behavior = .transient
        appPopover?.contentSize = NSSize(width: 500, height: 400) // 设置初始弹出窗口大小
        appPopover?.contentViewController = NSHostingController(rootView: ContentView().environmentObject(sharedTimer))
        
        // 监听计时器变化，更新菜单栏
        timerUpdateTask = Task {
            for await _ in sharedTimer.$timeRemaining.values {
                DispatchQueue.main.async {
                    if let button = self.statusItem?.button {
                        button.title = sharedTimer.formattedTime
                    }
                }
            }
        }
        
        // 激活应用
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
    
    @objc func togglePopover() {
        if let popover = appPopover {
            if popover.isShown {
                popover.performClose(nil)
            } else {
                if let button = statusItem?.button {
                    popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
                }
            }
        }
    }
    
    func closePopover() {
        appPopover?.performClose(nil)
    }
}

// 专注会话模型
struct FocusSession: Codable, Identifiable {
    var id = UUID()
    let date: Date
    let duration: Int // 分钟数
}

// 番茄钟计时器模型
class PomodoroTimer: ObservableObject, @unchecked Sendable {
    // 自定义时间设置
    @Published var workMinutes = 25 { didSet { if !isRunning && !isBreakTime { timeRemaining = workMinutes * 60 } } }
    @Published var breakMinutes = 5 { didSet { if !isRunning && isBreakTime { timeRemaining = breakMinutes * 60 } } }
    
    @Published var isRunning = false
    @Published var timeRemaining = 25 * 60 // 默认25分钟
    @Published var isBreakTime = false
    @Published var sessions: [FocusSession] = []
    
    private var timer: Timer?
    private let storage = FocusSessionStorage()
    
    init() {
        // 加载历史记录
        loadSessions()
    }
    
    func start() {
        guard !isRunning, timer == nil, timeRemaining > 0 else { return }
        isRunning = true
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.timeRemaining -= 1
            
            if self.timeRemaining <= 0 {
                self.completeSession()
            }
        }
    }
    
    func pause() {
        isRunning = false
        timer?.invalidate()
        timer = nil
    }
    
    func reset() {
        pause()
        isBreakTime = false
        timeRemaining = workMinutes * 60
    }
    
    private func completeSession() {
        pause()
        
        // 仅记录工作时长
        if !isBreakTime {
            let session = FocusSession(date: Date(), duration: workMinutes)
            sessions.append(session)
            saveSessions()
        }
        
        // 切换到下一个 session
        isBreakTime.toggle()
        timeRemaining = isBreakTime ? breakMinutes * 60 : workMinutes * 60
        start() // 自动开始下一个 session
    }
    
    func loadSessions() {
        sessions = storage.loadSessions()
    }
    
    func saveSessions() {
        storage.saveSessions(sessions)
    }
    
    var formattedTime: String {
        let minutes = timeRemaining / 60
        let seconds = timeRemaining % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }
}

// 专注会话存储管理
class FocusSessionStorage {
    private let filename = "focus_sessions.json"
    
    private var appSupportDirectoryURL: URL {
        let baseURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return baseURL.appendingPathComponent("focus", isDirectory: true)
    }
    
    private var fileURL: URL {
        return appSupportDirectoryURL.appendingPathComponent(filename)
    }
    
    private func ensureStorageDirectoryExists() throws {
        try FileManager.default.createDirectory(
            at: appSupportDirectoryURL,
            withIntermediateDirectories: true
        )
    }
    
    private var legacyFileURL: URL {
        let documentsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documentsURL.appendingPathComponent(filename)
    }
    
    func saveSessions(_ sessions: [FocusSession]) {
        do {
            try ensureStorageDirectoryExists()
            let encoder = JSONEncoder()
            encoder.outputFormatting = .prettyPrinted
            let data = try encoder.encode(sessions)
            try data.write(to: fileURL)
        } catch {
            print("Failed to save sessions: \(error)")
        }
    }
    
    func loadSessions() -> [FocusSession] {
        do {
            if FileManager.default.fileExists(atPath: fileURL.path) {
                let data = try Data(contentsOf: fileURL)
                let decoder = JSONDecoder()
                return try decoder.decode([FocusSession].self, from: data)
            }
            
            if FileManager.default.fileExists(atPath: legacyFileURL.path) {
                let data = try Data(contentsOf: legacyFileURL)
                let decoder = JSONDecoder()
                let sessions = try decoder.decode([FocusSession].self, from: data)
                saveSessions(sessions)
                return sessions
            }
        } catch {
            print("Failed to load sessions: \(error)")
        }
        return []
    }
}

struct ContentView: View {
    @EnvironmentObject var pomodoroTimer: PomodoroTimer
    @State private var selectedTab = 0
    
    var body: some View {
        ZStack {
            TabView(selection: $selectedTab) {
            // 番茄钟主界面
            VStack {
                Text("Pomodoro Timer")
                    .font(.largeTitle)
                    .padding()
                
                let totalTime = pomodoroTimer.isBreakTime ? pomodoroTimer.breakMinutes * 60 : pomodoroTimer.workMinutes * 60
                let progress = Double(pomodoroTimer.timeRemaining) / Double(totalTime)
                
                ZStack {
                    Circle()
                        .stroke(Color.gray.opacity(0.3), lineWidth: 15)
                        .frame(width: 200, height: 200)
                    
                    Circle()
                        .trim(from: 0.0, to: progress)
                        .stroke(Color.green, lineWidth: 15)
                        .rotationEffect(.degrees(-90))
                        .frame(width: 200, height: 200)
                        .animation(.linear, value: pomodoroTimer.timeRemaining)
                    
                    Text(pomodoroTimer.formattedTime)
                        .font(.system(size: 40, weight: .bold))
                        .foregroundColor(.green)
                }
                .padding()
                
                HStack {
                    Button(pomodoroTimer.isRunning ? "Pause" : "Start") {
                        if pomodoroTimer.isRunning {
                            pomodoroTimer.pause()
                        } else {
                            pomodoroTimer.start()
                        }
                    }
                    .padding()
                    .buttonStyle(.borderedProminent)
                    
                    Button("Reset") {
                        pomodoroTimer.reset()
                    }
                    .padding()
                    .buttonStyle(.bordered)
                }
            }
            .tabItem { Text("focus") }
            .tag(0)
            
            // 设置界面
            VStack(spacing: 20) {
                Text("Customize Time")
                    .font(.title2)
                
                VStack(spacing: 20) {
                    VStack {
                         Text("Work Time: \(pomodoroTimer.workMinutes) Minutes")
                              .font(.headline)
                        Slider(value: Binding(get: { Double(pomodoroTimer.workMinutes) }, set: { pomodoroTimer.workMinutes = Int($0) }), in: 5...60, step: 5)
                    }
                    
                    VStack {
                          Text("Break Time: \(pomodoroTimer.breakMinutes) Minutes")
                               .font(.headline)
                         Slider(value: Binding(get: { Double(pomodoroTimer.breakMinutes) }, set: { pomodoroTimer.breakMinutes = Int($0) }), in: 1...15, step: 1)
                      }
                }
                .padding(.horizontal)
            }
            .padding()
            .tabItem { Text("Settings").font(.title3) }
                             .tag(1)
            
            // 热力图界面
            HeatmapView(sessions: pomodoroTimer.sessions)
             .tabItem { Text("Record").font(.title3) }
             .tag(2)
        }
        .tabViewStyle(.automatic)
         .frame(maxWidth: .infinity, maxHeight: .infinity)
         .opacity(0.9)
        
        // Global exit button for all tabs
        HStack {
            Spacer()
            Button(action: {
                AppDelegate.shared?.closePopover()
            }) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundColor(.gray)
            }
            .padding(15)
            .buttonStyle(.plain)
            .help("Close")
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}
}

// 热力图视图
struct HeatmapView: View {
    let sessions: [FocusSession]
    let calendar = Calendar.current
    @State private var currentMonth = Date()
    
    // 日期格式化器
    private let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()
    
    // 根据日期分组会话
    private var sessionsByDate: [Date: Int] {
        var grouped: [Date: Int] = [:]
        for session in sessions {
            let day = calendar.startOfDay(for: session.date)
            grouped[day, default: 0] += session.duration
        }
        return grouped
    }
    
    // 获取当前月的所有日期，并确保从周一开始显示
    private var currentMonthDays: [Date] {
        let startOfMonth = calendar.dateComponents([.year, .month], from: currentMonth)
        let firstDay = calendar.date(from: startOfMonth)! // 确保有效日期
        let daysInMonth = calendar.range(of: .day, in: .month, for: firstDay)!.count
        var dates: [Date] = []
        
        // 先获取当前月所有日期
        for day in 0..<daysInMonth {
            if let date = calendar.date(byAdding: .day, value: day, to: firstDay) {
                dates.append(date)
            }
        }
        
        // 计算需要添加的前置天数以确保从周一开始
        let firstDayOfMonthWeekday = calendar.component(.weekday, from: dates.first!) // 1=Sunday, 2=Monday, ..., 7=Saturday
        let daysToAddBefore = (firstDayOfMonthWeekday - 2 + 7) % 7
        
        // 添加前置日期
        if daysToAddBefore > 0 {
            for i in 1...daysToAddBefore {
                if let date = calendar.date(byAdding: .day, value: -i, to: dates.first!) {
                    dates.insert(date, at: 0)
                }
            }
        }
        
        // 确保总天数是7的倍数
        let remainingDays = (7 - (dates.count % 7)) % 7
        if remainingDays > 0 {
            for i in 1...remainingDays {
                if let date = calendar.date(byAdding: .day, value: i, to: dates.last!) {
                    dates.append(date)
                }
            }
        }
        
        return dates
    }
    

    
    // 获取月份显示标签
    private var monthLabel: String {
          let formatter = DateFormatter()
          formatter.dateFormat = "MMM yyyy"
          formatter.locale = Locale(identifier: "en_US")
          return formatter.string(from: currentMonth)
      }
    
    // 月份切换功能
    private func previousMonth() {
        currentMonth = calendar.date(byAdding: .month, value: -1, to: currentMonth)!
    }
    
    private func nextMonth() {
        currentMonth = calendar.date(byAdding: .month, value: 1, to: currentMonth)!
    }
    
    // 计算颜色强度
    private func getColorForMinutes(_ minutes: Int) -> Color {
        switch minutes {
        case 0:
            return Color.gray.opacity(0.2)
        case 1...15:
            return Color.green.opacity(0.3)
        case 16...30:
            return Color.green.opacity(0.5)
        case 31...60:
            return Color.green.opacity(0.7)
        case 61...120:
            return Color.green.opacity(0.9)
        default:
            return Color.green.opacity(1.0)
        }
    }
    
    // 热力图方块子视图
    private struct HeatmapSquare: View {
        let date: Date
        let minutes: Int
        let color: Color
        let dateFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.timeStyle = .none
            return formatter
        }()
        
        @State private var showTooltip = false
        
        var body: some View {
            Rectangle()
             .frame(width: 40, height: 40)
             .cornerRadius(4)
             .foregroundColor(color)
                .onHover { isHovered in
                    self.showTooltip = isHovered
                    // 改变光标样式
                    if isHovered {
                        NSCursor.pointingHand.set()
                    } else {
                        NSCursor.arrow.set()
                    }
                }
                .popover(isPresented: $showTooltip) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(dateFormatter.string(from: date))
                            .font(.caption)
                            .foregroundColor(.black)
                        Text("Focused \(minutes) Minutes")
                             .font(.caption)
                            .foregroundColor(.gray)
                    }
                    .padding(8)
                    .background(Color.white)
                    .cornerRadius(8)
                    .shadow(radius: 2)
                }
        }
    }
    
    var body: some View {
        // 计算热力图所需的变量
        let days = currentMonthDays
        let daysPerWeek = 7
        let totalDays = days.count
        let weeks = Array(0..<((totalDays + daysPerWeek - 1) / daysPerWeek))
        
        return VStack(spacing: 10) {
            // 顶部标题和控制栏
            HStack(alignment: .center, spacing: 0) {
                Text("Focus Heatmap")
                    .font(.title2)
                
                Spacer()
                
                Button("Quit") {
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.bordered)
            }
            .overlay(
                HStack(spacing: 5) {
                    Button(action: previousMonth) {
                        Image(systemName: "chevron.left")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                
                    Text(monthLabel)
                        .font(.headline)
                
                    Button(action: nextMonth) {
                        Image(systemName: "chevron.right")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                },
                alignment: .center
            )
            
            // 热力图网格
            VStack(alignment: .center, spacing: 8) {
                // 遍历所有周
                ForEach(weeks, id: \.self) { week in
                    HStack(spacing: 6) {
                        // 遍历7天
                        ForEach(0..<daysPerWeek, id: \.self) { dayIndex in
                            let dateIndex = week * daysPerWeek + dayIndex
                            
                            if dateIndex < days.count {
                                let date = days[dateIndex]
                                let isCurrentMonth = calendar.isDate(date, equalTo: currentMonth, toGranularity: .month)
                                let minutes = isCurrentMonth ? sessionsByDate[date] ?? 0 : 0
                                let color = isCurrentMonth ? getColorForMinutes(minutes) : Color.gray.opacity(0.1)
                                
                                HeatmapSquare(date: date, minutes: minutes, color: color)
                            } else {
                                // 占位符
                                Rectangle()
                                    .frame(width: 32, height: 32)
                                    .cornerRadius(4)
                                    .foregroundColor(Color.gray.opacity(0.1))
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
