import SwiftUI

private struct UsageGroup: Identifiable {
    struct ID: Hashable {
        let uri: String
        let operation: String
        let model: String?
    }
    let id: ID
    let data: Object

    init?(_ data: Object) {
        guard let uri = data["uri"] as? String, let operation = data["operation"] as? String else { return nil }
        id = ID(uri:uri,operation:operation,model:data["model"] as? String)
        self.data = data
    }
}

@MainActor struct CallUsageDashboard: View {
    @ObservedObject var model: Model
    @Binding var selectedURI: String
    let accent: Color
    let operationName: (String) -> String
    let statusName: (Object) -> String
    let actions: (Object) -> AnyView
    @ReducedMotion private var reduceMotion

    private enum Period: String, CaseIterable {
        case today = "今天", yesterday = "昨天", date = "指定日期", all = "全部日期"
    }
    @State private var period: Period = .today
    @State private var day = Date()
    @State private var modelFilter = ""
    @State private var providerFilter = ""
    @State private var groups = [UsageGroup]()
    @State private var expandedResources = Set<String>()
    @State private var expandedGroups = Set<UsageGroup.ID>()
    @State private var callPages = [UsageGroup.ID:[Object]]()
    @State private var more = Set<UsageGroup.ID>()
    @State private var detailsLoading = Set<UsageGroup.ID>()
    @State private var loaded = false
    @State private var requestID = UUID()
    @State private var loading = false
    @State private var error: String?
    @State private var projectID: String?
    @State private var financials = Object()
    @State private var pricing = false
    @State private var budgeting = false
    @State private var financialRequest = UUID()
    private let refresh = Timer.publish(every:8,on:.main,in:.common).autoconnect()

    private var filtered: [UsageGroup] {
        channelGroups.filter { modelFilter.isEmpty || $0.id.model == modelFilter }
    }
    private var channelGroups: [UsageGroup] {
        groups.filter { (selectedURI.isEmpty || $0.id.uri == selectedURI) &&
            (providerFilter.isEmpty || providerID($0) == providerFilter) }
    }
    private var resources: [String] {
        Set(groups.map { $0.id.uri } + model.catalog.compactMap { $0["uri"] as? String }).sorted { name($0) < name($1) }
    }
    private var models: [String] {
        Set(channelGroups.compactMap { $0.id.model }).sorted()
    }
    private var providers: [String] {
        Set(groups.map(providerID).filter { !$0.isEmpty }).sorted { providerName($0) < providerName($1) }
    }
    private var dateFilter: Object {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for:Date())
        let start: Date
        switch period {
        case .all: return [:]
        case .today: start = today
        case .yesterday: start = calendar.date(byAdding:.day,value:-1,to:today) ?? today
        case .date: start = calendar.startOfDay(for:day)
        }
        let end = calendar.date(byAdding:.day,value:1,to:start) ?? start.addingTimeInterval(86_400)
        return ["start":Int(start.timeIntervalSince1970),"end":Int(end.timeIntervalSince1970)]
    }

    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            filters
            financialSummary
            if !filtered.isEmpty { overview }
            if let error {
                Label(L(error),systemImage:"exclamationmark.circle").foregroundStyle(.inkSoft)
            } else if loaded && filtered.isEmpty {
                VStack(alignment:.leading,spacing:5) {
                    Text(L("这段时间没有调用")).font(.headline)
                    Text("可以换个日期，或查看全部渠道。").foregroundStyle(.inkSoft)
                }.padding(.vertical,10)
            } else if !loaded {
                KeyPortWaitingLabel(L("正在读取用量…")).foregroundStyle(.inkSoft).padding(.vertical,10)
            }
            let grouped = Dictionary(grouping:filtered,by:{ $0.id.uri })
            ForEach(Set(filtered.map { $0.id.uri }).sorted {
                let left = grouped[$0]?.first?.data["latest"] as? Int ?? 0
                let right = grouped[$1]?.first?.data["latest"] as? Int ?? 0
                return left == right ? $0 < $1 : left > right
            },id:\.self) { uri in
                channel(uri,grouped[uri] ?? [])
            }
        }
        .onAppear {
            if !selectedURI.isEmpty { expandedResources.insert(selectedURI) }
            model.refreshProjects()
            fetchGroups()
            fetchFinancials()
        }
        .onReceive(refresh) { _ in if model.online { fetchGroups(); fetchFinancials() } }
        .onChange(of:model.online) { if $0 { model.refreshProjects(); fetchGroups(); fetchFinancials() } }
        .onChange(of:projectID) { _ in resetDate() }
        .onChange(of:modelFilter) { _ in fetchFinancials() }
        .onChange(of:providerFilter) { _ in fetchFinancials() }
        .onChange(of:period) { _ in resetDate() }
        .onChange(of:day) { _ in if period == .date { resetDate() } }
        .onChange(of:selectedURI) { uri in
            modelFilter = ""
            if !uri.isEmpty {
                providerFilter = ""
                expandedResources.insert(uri)
            }
            fetchFinancials()
        }
        .sheet(isPresented:$pricing) {
            OperationPriceEditor(model:model,uri:selectedURI,existing:financials["prices"] as? [Object] ?? []) {
                fetchFinancials()
            }
        }
        .sheet(isPresented:$budgeting) {
            if let projectID {
                ProjectBudgetEditor(model:model,id:projectID,budget:financials["budget"] as? Object ?? [:]) { fetchFinancials() }
            }
        }
    }

    private var filters: some View {
        VStack(alignment:.leading,spacing:9) {
            HStack(spacing:8) {
                if !model.projects.isEmpty {
                    Menu {
                        Button(L("全部项目")) { projectID = nil }
                        ForEach(model.projects.compactMap(ProjectFolderData.init),id:\.id) { project in
                            Button(project.name) { projectID = project.id }
                        }
                    } label: {
                        Text(model.projects.compactMap(ProjectFolderData.init).first { $0.id == projectID }?.name ?? L("全部项目"))
                    }.fixedSize().accessibilityLabel(L("筛选项目"))
                }
                KeyPortChoiceRow(values:Period.allCases,selection:period,spacing:2,
                                 inset:EdgeInsets(top:5,leading:12,bottom:5,trailing:12)) { choice in
                    period = choice
                } content: { choice, _ in
                    Text(L(choice.rawValue)).font(.system(size:12,weight:.medium))
                }
                .keyportTrack()
                Spacer(minLength:0)
                Button {
                    resetDate()
                } label: {
                    if loading && loaded { KeyPortDotSpinner(size:14) }
                    else { Image(systemName:"arrow.clockwise") }
                }.buttonStyle(KeyPortButtonStyle(kind:.quiet))
                    .disabled(loading).help(L("刷新用量")).accessibilityLabel(L("刷新用量"))
            }
            HStack(spacing:8) {
                Menu {
                    Button(L("全部渠道")) { selectedURI = ""; providerFilter = ""; modelFilter = "" }
                    if providers.count > 1 {
                        Section(L("服务商")) {
                            ForEach(providers,id:\.self) { id in
                                Button(providerName(id)) { selectedURI = ""; providerFilter = id; modelFilter = "" }
                            }
                        }
                    }
                    Section(L("资源")) {
                        ForEach(resources,id:\.self) { uri in Button(name(uri)) { selectedURI = uri } }
                    }
                } label: {
                    Text(!selectedURI.isEmpty ? name(selectedURI) : providerFilter.isEmpty ? L("全部渠道") : providerName(providerFilter))
                        .lineLimit(1)
                }
                    .fixedSize()
                if !models.isEmpty || !modelFilter.isEmpty {
                    Menu {
                        Button(L("全部模型")) { modelFilter = "" }
                        Divider()
                        ForEach(models,id:\.self) { item in Button(item) { modelFilter = item } }
                    } label: { Text(modelFilter.isEmpty ? L("全部模型") : modelFilter).lineLimit(1) }
                        .fixedSize()
                }
                if period == .date {
                    DatePicker(L("用量日期"),selection:$day,in:...Date(),displayedComponents:.date)
                        .labelsHidden()
                }
                Spacer(minLength:0)
            }
        }
    }

    private var overview: some View {
        let calls = sum("count",filtered)
        let measured = sum("metered",filtered)
        let cached = sum("cacheReadTokens",filtered)
        let cacheInput = sum("cacheInputTokens",filtered)
        let meter = cacheInput > 0 ? (Double(cached) / Double(cacheInput)).formatted(.percent.precision(.fractionLength(1))) : "—"
        let input = sum("inputTokens",filtered), output = sum("outputTokens",filtered)
        return VStack(alignment:.leading,spacing:7) {
            HStack(spacing:8) {
                metric(L("调用记录"),number(calls),L("包含成功、失败和拦截"))
                if measured > 0 {
                    metric(L("已计量 Token"),number(input+output),L("输入 %@ · 输出 %@",number(input),number(output)))
                }
                if cacheInput > 0 {
                    metric(L("输入缓存命中"),meter,L("%@ Token 命中",number(cached)))
                }
            }
        }
    }

    private func metric(_ label: String,_ value: String,_ detail: String) -> some View {
        VStack(alignment:.leading,spacing:5) {
            Text(label).font(.caption).foregroundStyle(.inkSoft)
            Text(value).font(.keyportFigure(23)).minimumScaleFactor(0.6).lineLimit(1)
            Text(detail).font(.caption2).foregroundStyle(.inkSoft).lineLimit(1)
        }.frame(maxWidth:.infinity,alignment:.leading).padding(12)
            .keyportCard(radius:KeyPortShape.medium+1)
    }

    private func channel(_ uri: String,_ entries: [UsageGroup]) -> some View {
        let open = expandedResources.contains(uri)
        return VStack(spacing:0) {
            Button {
                if open { expandedResources.remove(uri) } else { expandedResources.insert(uri) }
            } label: {
                HStack(spacing:10) {
                    DisclosureChevron(expanded:open,size:10)
                        .foregroundStyle(.inkSoft)
                    VStack(alignment:.leading,spacing:3) {
                        Text(name(uri)).font(.keyportHeadline).foregroundStyle(.ink).lineLimit(1)
                        Text(brand(uri,rows:entries) + " · " + uri).font(.caption).foregroundStyle(.inkSoft).lineLimit(1)
                    }
                    Spacer()
                    let tokens = sum("inputTokens",entries) + sum("outputTokens",entries)
                    if tokens > 0 { Text("\(number(tokens)) Token").foregroundStyle(.inkSoft) }
                    Text(L("%@ 次",sum("count",entries).formatted())).monospacedDigit()
                }.padding(12).frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
            }.buttonStyle(KeyPortButtonStyle(kind:.quiet))
                .accessibilityLabel(L(open ? "折叠 %@" : "展开 %@",name(uri)))
            if open {
                ForEach(entries) { entry in
                    Divider().padding(.horizontal,12)
                    operation(entry)
                }
            }
        }
        .keyportCard(radius:KeyPortShape.large-1)
        .animation(KeyPortMotion.resolve(KeyPortMotion.reveal,reduced:reduceMotion),value:open)
    }

    private func operation(_ group: UsageGroup) -> some View {
        let key = group.id
        let open = expandedGroups.contains(key)
        return VStack(alignment:.leading,spacing:0) {
            Button {
                if open { expandedGroups.remove(key) }
                else {
                    expandedGroups.insert(key)
                    if callPages[key] == nil { fetchCalls(key) }
                }
            } label: {
                HStack(spacing:9) {
                    DisclosureChevron(expanded:open,size:10)
                    VStack(alignment:.leading,spacing:3) {
                        Text(key.model ?? operationName(key.operation)).font(.callout.weight(.medium)).lineLimit(1)
                        if key.model != nil { Text(operationName(key.operation)).font(.caption).foregroundStyle(.inkSoft) }
                        if let first = group.data["firstTokenMS"] as? Double {
                            Text(L("平均首字 %@",seconds(first))).font(.caption).foregroundStyle(.inkSoft)
                        }
                    }
                    Spacer()
                    if let speed = group.data["tokensPerSecond"] as? Double {
                        Text(speed.formatted(.number.precision(.fractionLength(1))) + " tok/s").foregroundStyle(.inkSoft)
                    }
                    Text(L("%@ 次",(group.data["count"] as? Int ?? 0).formatted()))
                }.padding(.leading,16).padding(.trailing,9).padding(.vertical,5).contentShape(Rectangle())
            }.buttonStyle(KeyPortButtonStyle(kind:.quiet))
                .accessibilityLabel(L(open ? "折叠 %@" : "展开 %@",
                    [key.model,operationName(key.operation)].compactMap { $0 }.joined(separator:" ")))
            if open {
                if detailsLoading.contains(key) && callPages[key] == nil {
                    KeyPortDotSpinner(size:18,label:L("正在读取调用明细")).padding(12)
                }
                ForEach(callPages[key] ?? [],id:\.auditID) { call in requestRow(call) }
                if more.contains(key) {
                    Button { fetchCalls(key,append:true) } label: {
                        KeyPortWaitingLabel(detailsLoading.contains(key) ? L("正在读取…") : L("更多调用"),
                                           waiting:detailsLoading.contains(key))
                    }.padding(10).disabled(detailsLoading.contains(key))
                }
            }
        }
    }

    private func requestRow(_ call: Object) -> some View {
        VStack(alignment:.leading,spacing:5) {
            Divider()
            HStack(spacing:10) {
                if let time = call["at"] as? Int {
                    Text(Date(timeIntervalSince1970:Double(time)),format:.dateTime.month().day().hour().minute().second())
                        .monospacedDigit()
                }
                Text(statusName(call)).foregroundStyle(.inkSoft)
                Spacer()
                if let charge = call["charge"] as? Object,
                   let amount = charge["amount"] as? String, let currency = charge["currency"] as? String {
                    Text(amount + " " + currency + " · " + chargeState(charge["state"] as? String ?? ""))
                } else if call["charge"] == nil, let amount = call["estimatedUSD"] as? Double {
                    Text(L("%@ 估算",cost(amount)))
                }
                actions(call)
            }.font(.caption)
            let values = metrics(call)
            if !values.isEmpty { Text(values.joined(separator:"  ·  ")).font(.caption).foregroundStyle(.inkSoft) }
            if let reason = call["reason"] as? String { Text(reason).font(.caption).foregroundStyle(.inkSoft) }
        }.padding(.leading,29).padding(.trailing,12).padding(.bottom,9)
    }

    private func chargeState(_ state: String) -> String {
        switch state {
        case "confirmed": return L("已确认")
        case "reserved": return L("预留")
        default: return L("估算")
        }
    }

    private func metrics(_ call: Object) -> [String] {
        var values = [String]()
        if let input = call["inputTokens"] as? Int { values.append(L("输入 %@",number(input))) }
        if let output = call["outputTokens"] as? Int { values.append(L("输出 %@",number(output))) }
        if let reserved = call["tokenReservation"] as? Int { values.append(L("待确认额度 %@ Token",number(reserved))) }
        if let cache = call["cacheReadTokens"] as? Int { values.append(L("缓存命中 %@",number(cache))) }
        if let cache = call["cacheWriteTokens"] as? Int, cache > 0 { values.append(L("缓存写入 %@",number(cache))) }
        if let credits = call["credits"] as? Int { values.append(L("%d 积分",credits)) }
        if let first = call["firstTokenMS"] as? Double { values.append(L("首字 %@",seconds(first))) }
        if let speed = call["tokensPerSecond"] as? Double { values.append(speed.formatted(.number.precision(.fractionLength(1))) + " tok/s") }
        if let duration = call["latencyMS"] as? Double { values.append(L("总耗时 %@",seconds(duration))) }
        return values
    }

    private func name(_ uri: String) -> String {
        model.catalog.first { $0["uri"] as? String == uri }?["displayName"] as? String ?? String(uri.dropFirst("keyport://api/".count))
    }
    private func brand(_ uri: String,rows: [UsageGroup]) -> String {
        if let name = model.catalog.first(where:{ $0["uri"] as? String == uri })?["providerName"] as? String { return name }
        let provider = rows.map(providerID).first { !$0.isEmpty } ?? ""
        return providerName(provider)
    }
    private func providerID(_ group: UsageGroup) -> String {
        model.catalog.first { $0["uri"] as? String == group.id.uri }?["provider"] as? String
            ?? group.data["provider"] as? String ?? ""
    }
    private func providerName(_ provider: String) -> String {
        switch provider {
        case "custom", "openai-compatible": return L("自定义 API")
        case "fixture": return L("演示资源")
        case "": return L("API 资源")
        default: return ProviderCatalog.provider(provider)?.name ?? provider
        }
    }
    private func sum(_ field: String,_ rows: [UsageGroup]) -> Int { rows.reduce(0) { $0 + ($1.data[field] as? Int ?? 0) } }
    private func number(_ n: Int) -> String { n.formatted() }
    private func seconds(_ ms: Double) -> String {
        (ms / 1000).formatted(.number.precision(.fractionLength(2))) + " s"
    }
    private func cost(_ usd: Double) -> String {
        usd.formatted(.currency(code:"USD").precision(.fractionLength(2...8)))
    }

    private func resetDate() {
        financials = [:]
        requestID = UUID()
        loading = false
        loaded = false
        groups = []
        callPages = [:]
        more = []
        detailsLoading = []
        error = nil
        expandedGroups = []
        fetchGroups()
        fetchFinancials()
    }
    private func fetchGroups() {
        guard !loading else { return }
        let id = requestID
        loading = true
        var query = dateFilter.merging(["action":"usageDashboard"]) { _, new in new }
        query["projectID"] = projectID
        model.request(query) { result in
            guard requestID == id else { return }
            loading = false
            switch result {
            case .success(let data):
                groups = (data["groups"] as? [Object] ?? []).compactMap(UsageGroup.init)
                loaded = true
                error = nil
            case .failure(let failure):
                error = (failure as? Failure)?.message ?? "暂时无法读取调用用量"
            }
        }
    }
    private func fetchCalls(_ key: UsageGroup.ID,append: Bool = false) {
        guard detailsLoading.insert(key).inserted else { return }
        let id = requestID
        var query = dateFilter
        query["action"] = "usageDashboard"
        query["projectID"] = projectID
        query["details"] = true
        query["uri"] = key.uri
        query["operation"] = key.operation
        query["model"] = key.model
        query["withoutModel"] = key.model == nil
        query["offset"] = append ? callPages[key]?.count ?? 0 : 0
        model.request(query) { result in
            guard requestID == id else { return }
            detailsLoading.remove(key)
            switch result {
            case .success(let data):
                let rows = data["calls"] as? [Object] ?? []
                let existing = append ? callPages[key] ?? [] : []
                let previous = Set(existing.map(\.auditID))
                callPages[key] = existing + rows.filter { !previous.contains($0.auditID) }
                if data["hasMore"] as? Bool == true { more.insert(key) } else { more.remove(key) }
            case .failure(let failure):
                error = (failure as? Failure)?.message ?? "暂时无法读取调用明细"
            }
        }
    }
}

private extension Dictionary where Key == String, Value == Any {
    var auditID: String { self["id"] as? String ?? "" }
}

extension CallUsageDashboard {
    private var financialSummary: some View {
        let totals = financials["totals"] as? [String:[String:String]] ?? [:]
        let quantities = financials["quantities"] as? [String:String] ?? [:]
        let unknown = financials["unknown"] as? Int ?? 0
        let budget = financials["budget"] as? Object
        return VStack(alignment:.leading,spacing:9) {
            HStack {
                Text(L("费用与预算")).font(.headline)
                Spacer()
                if projectID != nil {
                    Button(budget == nil ? L("设置月预算") : L("编辑月预算")) { budgeting = true }
                        .buttonStyle(KeyPortButtonStyle(compact:true))
                }
                Button(L("管理价格")) { pricing = true }
                    .buttonStyle(KeyPortButtonStyle(compact:true))
            }
            ForEach(totals.keys.sorted(),id:\.self) { currency in
                let values = totals[currency] ?? [:]
                HStack(spacing:16) {
                    Text(currency).font(.caption.weight(.semibold))
                    chargeMetric(L("已确认"),values["confirmed"])
                    chargeMetric(L("估算"),values["estimated"])
                    chargeMetric(L("预留"),values["reserved"])
                }
            }
            if unknown > 0 { Text(L("%d 笔费用未知",unknown)).font(.caption).foregroundStyle(.inkSoft) }
            if !quantities.isEmpty {
                Text(quantities.keys.sorted().map { Self.unitTitle($0) + " " + (quantities[$0] ?? "") }.joined(separator:" · "))
                    .font(.caption).foregroundStyle(.inkSoft)
            }
            if let budget, let currency = budget["currency"] as? String, let limit = budget["limit"] as? String,
               let used = budget["used"] as? String {
                let warning = budget["warning"] as? String
                Text(L("本月 %@ / %@ %@",used,limit,currency))
                    .font(.callout.monospacedDigit()).foregroundStyle(.ink)
                if warning == "near" || warning == "exceeded" {
                    Label(warning == "near" ? L("已接近月预算") : L("已达到月预算"),systemImage:"exclamationmark.circle")
                        .font(.caption).foregroundStyle(Color(nsColor:.keyport(\.pending)))
                }
                if let missing = budget["unknown"] as? Int, missing > 0 {
                    Text(L("本月另有 %d 笔费用未知",missing)).font(.caption).foregroundStyle(.inkSoft)
                }
            }
        }
        .padding(12).keyportCard()
    }

    fileprivate static func unitTitle(_ unit: String) -> String {
        switch unit {
        case "request": return L("请求次数")
        case "image": return L("图片张数")
        case "video_second": return L("视频秒数")
        case "character": return L("字符数")
        case "credit": return L("积分")
        default: return unit
        }
    }

    private func chargeMetric(_ title: String,_ value: String?) -> some View {
        VStack(alignment:.leading,spacing:3) {
            Text(title).font(.caption2).foregroundStyle(.inkSoft)
            Text(value ?? "—").font(.callout.monospacedDigit()).foregroundStyle(.ink)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    private func fetchFinancials() {
        let id = UUID()
        financialRequest = id
        var query = dateFilter
        query["action"] = "projectFinancials"
        query["projectID"] = projectID
        query["uri"] = selectedURI
        query["model"] = modelFilter
        query["provider"] = providerFilter
        query["prices"] = true
        model.request(query) { response in
            guard financialRequest == id else { return }
            if case .success(let value) = response { financials = value }
        }
    }
}

@MainActor private struct ProjectBudgetEditor: View {
    @ObservedObject var model: Model
    @Environment(\.dismiss) private var dismiss
    let id: String
    let changed: () -> Void
    @State private var currency: String
    @State private var amount: String
    @State private var processing = false
    @State private var feedback: String?

    init(model: Model,id: String,budget: Object,changed: @escaping () -> Void) {
        self.model = model
        self.id = id
        self.changed = changed
        _currency = State(initialValue:budget["currency"] as? String ?? "USD")
        _amount = State(initialValue:budget["limit"] as? String ?? "")
    }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text(L("项目月预算")).font(.keyportPanelTitle)
            Text(L("已确认、估算与预留费用合计达到 80% 时提醒。"))
                .font(.callout).foregroundStyle(.inkSoft)
            TextField(L("预算金额"),text:$amount)
            TextField(L("币种"),text:$currency)
            if let feedback { Text(L(feedback)).font(.caption).foregroundStyle(Color(nsColor:.keyport(\.pending))) }
            HStack {
                if !amount.isEmpty {
                    Button(L("移除预算")) { save("") }.buttonStyle(KeyPortButtonStyle(compact:true)).disabled(processing)
                }
                Spacer()
                Button(L("取消")) { dismiss() }.keyboardShortcut(.cancelAction).disabled(processing)
                Button(L("保存")) { save(trimmed(amount)) }.buttonStyle(.keyportPrimary)
                    .disabled(processing || trimmed(amount).isEmpty)
            }
        }.padding(24).frame(width:390).textFieldStyle(.roundedBorder)
    }

    private func save(_ amount: String) {
        processing = true
        model.request(["action":"projectBudget","projectID":id,"currency":trimmed(currency).uppercased(),"limit":amount]) { result in
            processing = false
            switch result {
            case .success: changed(); dismiss()
            case .failure(let error): feedback = (error as? Failure)?.message ?? "操作失败"
            }
        }
    }
}

@MainActor private struct OperationPriceEditor: View {
    @ObservedObject var model: Model
    @Environment(\.dismiss) private var dismiss
    let changed: () -> Void
    let existing: [Object]
    @State private var uri: String
    @State private var operation = ""
    @State private var unit = "request"
    @State private var currency = "USD"
    @State private var price = ""
    @State private var input = ""
    @State private var output = ""
    @State private var billed = ""
    @State private var working = false
    @State private var feedback: String?
    @State private var synced: Int?

    init(model: Model,uri: String,existing: [Object],changed: @escaping () -> Void) {
        self.model = model
        self.existing = existing
        self.changed = changed
        _uri = State(initialValue:uri)
    }

    private var resource: Object? { model.catalog.first { $0["uri"] as? String == uri } }
    private var operations: [Object] { resource?["operations"] as? [Object] ?? [] }
    private var currentRule: Object? {
        existing.first { $0["uri"] as? String == uri && $0["operation"] as? String == operation }?["rule"] as? Object
    }

    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text(L("管理价格")).font(.keyportPanelTitle)
                Spacer()
                Button(L("同步公开模型价格")) { sync() }.buttonStyle(KeyPortButtonStyle(compact:true))
            }
            Picker(L("资源"),selection:$uri) {
                Text(L("选择资源")).tag("")
                ForEach(model.catalog.compactMap { $0["uri"] as? String },id:\.self) { id in
                    Text(model.catalog.first { $0["uri"] as? String == id }?["displayName"] as? String ?? id).tag(id)
                }
            }
            if !operations.isEmpty {
                Picker(L("操作"),selection:$operation) {
                    Text(L("选择操作")).tag("")
                    ForEach(operations.compactMap { $0["name"] as? String },id:\.self) { Text($0).tag($0) }
                }
            }
            if !operation.isEmpty {
                Picker(L("计费单位"),selection:$unit) {
                    ForEach(OperationMetering.units,id:\.self) { Text(CallUsageDashboard.unitTitle($0)).tag($0) }
                }
                HStack {
                    TextField(L("单价"),text:$price)
                    TextField(L("币种"),text:$currency).frame(width:90)
                }
                TextField(L("请求数量字段（可选）"),text:$input,prompt:Text("/body/n"))
                TextField(L("响应数量字段（可选）"),text:$output,prompt:Text("/usage/generated_images"))
                TextField(L("上游实际扣费字段（可选）"),text:$billed,prompt:Text("/usage/billed_amount"))
            }
            if let feedback { Text(L(feedback)).font(.caption).foregroundStyle(.inkSoft) }
            if let synced { Text(L("已同步 %d 个公开模型价格",synced)).font(.caption).foregroundStyle(.inkSoft) }
            HStack {
                if currentRule != nil { Button(L("移除自定义价格")) { save(remove:true) }.buttonStyle(KeyPortButtonStyle(compact:true)) }
                Spacer()
                Button(L("完成")) { dismiss() }.keyboardShortcut(.cancelAction)
                if !operation.isEmpty {
                    Button(L("保存")) { save(remove:false) }.buttonStyle(.keyportPrimary).disabled(trimmed(price).isEmpty)
                }
            }
        }
        .padding(24).frame(width:500).textFieldStyle(.roundedBorder).disabled(working)
        .onChange(of:uri) { _ in operation = "" }
        .onChange(of:operation) { _ in loadRule() }
    }

    private func loadRule() {
        let raw = currentRule ?? operations.first { $0["name"] as? String == operation }?["metering"] as? Object ?? [:]
        unit = raw["unit"] as? String ?? "request"
        currency = raw["currency"] as? String ?? "USD"
        price = raw["unitPrice"] as? String ?? ""
        input = raw["quantityPointer"] as? String ?? ""
        output = raw["responseQuantityPointer"] as? String ?? ""
        billed = raw["billedAmountPointer"] as? String ?? ""
    }

    private func save(remove: Bool) {
        var request: Object = ["action":"operationPrice","uri":uri,"operation":operation]
        if !remove {
            var rule: Object = ["unit":unit,"currency":trimmed(currency).uppercased(),"unitPrice":trimmed(price)]
            for (key,value) in [("quantityPointer",input),("responseQuantityPointer",output),("billedAmountPointer",billed)] {
                if !trimmed(value).isEmpty { rule[key] = trimmed(value) }
            }
            request["rule"] = rule
        }
        perform(request) { _ in changed(); dismiss() }
    }

    private func sync() {
        perform(["action":"syncModelPrices"]) { data in
            synced = data["count"] as? Int
            changed()
        }
    }

    private func perform(_ request: Object,done: @escaping (Object) -> Void) {
        working = true
        feedback = nil
        model.request(request) { result in
            working = false
            switch result {
            case .success(let data): done(data)
            case .failure(let error): feedback = (error as? Failure)?.message ?? "操作失败"
            }
        }
    }
}
