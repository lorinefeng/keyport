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
            if !filtered.isEmpty { overview }
            if let error {
                Label(error,systemImage:"exclamationmark.circle").foregroundStyle(.secondary)
            } else if loaded && filtered.isEmpty {
                VStack(alignment:.leading,spacing:5) {
                    Text("这段时间没有调用").font(.headline)
                    Text("可以换个日期，或查看全部渠道。").foregroundStyle(.secondary)
                }.padding(.vertical,10)
            } else if !loaded {
                KeyPortWaitingLabel("正在读取用量…").foregroundStyle(.secondary).padding(.vertical,10)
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
            fetchGroups()
        }
        .onReceive(refresh) { _ in if model.online { fetchGroups() } }
        .onChange(of:model.online) { if $0 { fetchGroups() } }
        .onChange(of:period) { _ in resetDate() }
        .onChange(of:day) { _ in if period == .date { resetDate() } }
        .onChange(of:selectedURI) { uri in
            modelFilter = ""
            if !uri.isEmpty {
                providerFilter = ""
                expandedResources.insert(uri)
            }
        }
    }

    private var filters: some View {
        VStack(alignment:.leading,spacing:9) {
            HStack(spacing:8) {
                ForEach(Period.allCases,id:\.self) { choice in
                    Button(choice.rawValue) { period = choice }
                        .buttonStyle(ResourceActionStyle(accent:accent,selected:period == choice))
                }
                Spacer(minLength:0)
                Button {
                    resetDate()
                } label: {
                    if loading && loaded { KeyPortDotSpinner(size:14) }
                    else { Image(systemName:"arrow.clockwise") }
                }.buttonStyle(ResourceActionStyle(accent:accent,outline:false))
                    .disabled(loading).help("刷新用量").accessibilityLabel("刷新用量")
            }
            HStack(spacing:8) {
                Menu {
                    Button("全部渠道") { selectedURI = ""; providerFilter = ""; modelFilter = "" }
                    if providers.count > 1 {
                        Section("服务商") {
                            ForEach(providers,id:\.self) { id in
                                Button(providerName(id)) { selectedURI = ""; providerFilter = id; modelFilter = "" }
                            }
                        }
                    }
                    Section("资源") {
                        ForEach(resources,id:\.self) { uri in Button(name(uri)) { selectedURI = uri } }
                    }
                } label: {
                    Text(!selectedURI.isEmpty ? name(selectedURI) : providerFilter.isEmpty ? "全部渠道" : providerName(providerFilter))
                        .lineLimit(1)
                }
                    .fixedSize()
                if !models.isEmpty || !modelFilter.isEmpty {
                    Menu {
                        Button("全部模型") { modelFilter = "" }
                        Divider()
                        ForEach(models,id:\.self) { item in Button(item) { modelFilter = item } }
                    } label: { Text(modelFilter.isEmpty ? "全部模型" : modelFilter).lineLimit(1) }
                        .fixedSize()
                }
                if period == .date {
                    DatePicker("用量日期",selection:$day,in:...Date(),displayedComponents:.date)
                        .labelsHidden()
                }
                Spacer(minLength:0)
            }
        }
    }

    private var overview: some View {
        let calls = sum("count",filtered)
        let measured = sum("metered",filtered)
        let priced = sum("priced",filtered)
        let cached = sum("cacheReadTokens",filtered)
        let cacheInput = sum("cacheInputTokens",filtered)
        let meter = cacheInput > 0 ? (Double(cached) / Double(cacheInput)).formatted(.percent.precision(.fractionLength(1))) : "—"
        let input = sum("inputTokens",filtered), output = sum("outputTokens",filtered)
        return VStack(alignment:.leading,spacing:7) {
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(minimum:0),spacing:8),count:4),spacing:8) {
                metric("调用记录",number(calls),"包含成功、失败和拦截")
                metric("已计量 Token",measured > 0 ? number(input+output) : "—",
                       measured > 0 ? "输入 \(number(input)) · 输出 \(number(output))" : "等待上游回报")
                metric("输入缓存命中",meter,cacheInput > 0 ? "\(number(cached)) Token 命中" : "等待上游回报")
                metric("已定价用量 · 估算",priced > 0 ? cost(filtered.reduce(0) { $0 + ($1.data["estimatedUSD"] as? Double ?? 0) }) : "—",
                       priced > 0 ? "\(priced) 笔已计价 · USD" : "暂无匹配公开单价")
            }
            if priced > 0 {
                Text("按官方公开峰值单价估算，实际扣费以服务商账单为准。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func metric(_ label: String,_ value: String,_ detail: String) -> some View {
        VStack(alignment:.leading,spacing:5) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(size:20,weight:.semibold)).monospacedDigit().minimumScaleFactor(0.6).lineLimit(1)
            Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }.frame(maxWidth:.infinity,alignment:.leading).padding(11)
            .background(Color.primary.opacity(0.04),in:RoundedRectangle(cornerRadius:9))
    }

    private func channel(_ uri: String,_ entries: [UsageGroup]) -> some View {
        let open = expandedResources.contains(uri)
        return VStack(spacing:0) {
            Button {
                if open { expandedResources.remove(uri) } else { expandedResources.insert(uri) }
            } label: {
                HStack(spacing:10) {
                    Image(systemName:open ? "chevron.down" : "chevron.right")
                        .foregroundStyle(.secondary).frame(width:12)
                    VStack(alignment:.leading,spacing:3) {
                        Text(name(uri)).font(.headline).lineLimit(1)
                        Text(brand(uri,rows:entries) + " · " + uri).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    let tokens = sum("inputTokens",entries) + sum("outputTokens",entries)
                    if tokens > 0 { Text("\(number(tokens)) Token").foregroundStyle(.secondary) }
                    Text("\(sum("count",entries)) 次").monospacedDigit()
                }.padding(12).frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
            }.buttonStyle(ResourceActionStyle(accent:accent,outline:false))
                .accessibilityLabel("\(open ? "折叠" : "展开") " + name(uri))
            if open {
                ForEach(entries) { entry in
                    Divider().padding(.horizontal,12)
                    operation(entry)
                }
            }
        }.background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:10))
            .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(Color.primary.opacity(0.11)))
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
                    Image(systemName:open ? "chevron.down" : "chevron.right").frame(width:12)
                    VStack(alignment:.leading,spacing:3) {
                        Text(key.model ?? operationName(key.operation)).font(.callout.weight(.medium)).lineLimit(1)
                        if key.model != nil { Text(operationName(key.operation)).font(.caption).foregroundStyle(.secondary) }
                        if let first = group.data["firstTokenMS"] as? Double {
                            Text("平均首字 " + seconds(first)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if let speed = group.data["tokensPerSecond"] as? Double {
                        Text(speed.formatted(.number.precision(.fractionLength(1))) + " tok/s").foregroundStyle(.secondary)
                    }
                    Text("\(group.data["count"] as? Int ?? 0) 次")
                }.padding(.leading,16).padding(.trailing,9).padding(.vertical,5).contentShape(Rectangle())
            }.buttonStyle(ResourceActionStyle(accent:accent,outline:false))
                .accessibilityLabel("\(open ? "折叠" : "展开") " +
                    [key.model,operationName(key.operation)].compactMap { $0 }.joined(separator:" "))
            if open {
                if detailsLoading.contains(key) && callPages[key] == nil {
                    KeyPortDotSpinner(size:18,label:"正在读取调用明细").padding(12)
                }
                ForEach(callPages[key] ?? [],id:\.auditID) { call in requestRow(call) }
                if more.contains(key) {
                    Button { fetchCalls(key,append:true) } label: {
                        KeyPortWaitingLabel(detailsLoading.contains(key) ? "正在读取…" : "更多调用",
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
                Text(statusName(call)).foregroundStyle(.secondary)
                Spacer()
                if let amount = call["estimatedUSD"] as? Double { Text(cost(amount) + " 估算") }
                actions(call)
            }.font(.caption)
            let values = metrics(call)
            if !values.isEmpty { Text(values.joined(separator:"  ·  ")).font(.caption).foregroundStyle(.secondary) }
            if let reason = call["reason"] as? String { Text(reason).font(.caption).foregroundStyle(.secondary) }
        }.padding(.leading,29).padding(.trailing,12).padding(.bottom,9)
    }

    private func metrics(_ call: Object) -> [String] {
        var values = [String]()
        if let input = call["inputTokens"] as? Int { values.append("输入 \(number(input))") }
        if let output = call["outputTokens"] as? Int { values.append("输出 \(number(output))") }
        if let reserved = call["tokenReservation"] as? Int { values.append("待确认额度 \(number(reserved)) Token") }
        if let cache = call["cacheReadTokens"] as? Int { values.append("缓存命中 \(number(cache))") }
        if let cache = call["cacheWriteTokens"] as? Int, cache > 0 { values.append("缓存写入 \(number(cache))") }
        if let credits = call["credits"] as? Int { values.append("\(credits) 积分") }
        if let first = call["firstTokenMS"] as? Double { values.append("首字 " + seconds(first)) }
        if let speed = call["tokensPerSecond"] as? Double { values.append(speed.formatted(.number.precision(.fractionLength(1))) + " tok/s") }
        if let duration = call["latencyMS"] as? Double { values.append("总耗时 " + seconds(duration)) }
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
        case "custom", "openai-compatible": return "自定义 API"
        case "fixture": return "演示资源"
        case "": return "API 资源"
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
    }
    private func fetchGroups() {
        guard !loading else { return }
        let id = requestID
        loading = true
        model.request(dateFilter.merging(["action":"usageDashboard"]) { _, new in new }) { result in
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
