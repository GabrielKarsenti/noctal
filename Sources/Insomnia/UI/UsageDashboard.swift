import Cocoa
import WebKit
import UniformTypeIdentifiers

import SwiftUI

@MainActor @Observable final class UsageDashboard: NSObject, WKScriptMessageHandler, WKNavigationDelegate, NSWindowDelegate {
    private var window: NSWindow!
    private(set) var web: WKWebView!
    private var assetURL = Bundle.main.resourceURL
    #if DEBUG
    func loadTestAssets(_ folder: URL) {
        assetURL = folder
        prepare()
    }
    #endif
    static let shared = UsageDashboard()

    private(set) var usageSummary: UsageSummary?
    private(set) var refreshing = false
    private var importingChatGPT = false
    private var processes: [Process] = []

    func attach(_ manager: SessionManager, openControls: @escaping () -> Void) {
        prepare()
        let control = NSTitlebarAccessoryViewController()
        control.layoutAttribute = .right
        control.view = NSHostingView(rootView: QuotaTitleBar(manager:manager, open:openControls))
        control.view.frame.size = NSSize(width: 470, height: 30)
        window.addTitlebarAccessoryViewController(control)
    }
    func prepare() {
        guard window == nil else { return }
        let config = WKWebViewConfiguration()
        #if DEBUG
        if assetURL != Bundle.main.resourceURL { config.websiteDataStore = .nonPersistent() }
        #endif
        config.userContentController.add(self, name: "analytics")
        web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = self
        web.setValue(false, forKey: "drawsBackground")
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1260, height: 840), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Noctal · Usage"
        window.minSize = NSSize(width: 940, height: 680)
        window.isReleasedWhenClosed = false
        window.contentView = web
        window.delegate = self
        window.setFrameAutosaveName("AIUsageMainWindow")
        window.center()
        if let url = assetURL?.appending(path:"index.html") {
            web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
    }
    func shutdown() {
        web?.configuration.userContentController.removeScriptMessageHandler(forName: "analytics")
        for process in processes where process.isRunning { process.terminate() }
    }
    func showDashboard() {
        prepare()
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
    func refreshMenu(){prepare(); web.evaluateJavaScript("refreshData()", completionHandler:nil)}
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        if let url = navigationAction.request.url, url.isFileURL, url.standardizedFileURL == assetURL?.appending(path:"index.html").standardizedFileURL {decisionHandler(.allow)} else {decisionHandler(.cancel)}
    }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, message.webView === web, let body=message.body as? [String:Any],let type=body["type"] as? String else{return}
        if type == "load", !refreshing {
            refreshing = true

            runCollector(arguments: ["scan"], channel: "data")
        }
        if type == "importChatGPT" { chooseChatGPTExport() }
        if type == "importClaude" { chooseClaudeExport() }
        if type == "openClaude", let id = body["id"] as? String,
           id.range(of: "^[a-fA-F0-9-]{20,50}$", options: .regularExpression) != nil,
           let url = URL(string: "https://claude.ai/chat/\(id)") { NSWorkspace.shared.open(url) }
        if type == "openChatGPT", let id = body["id"] as? String,
           id.range(of: "^[a-fA-F0-9-]{20,50}$", options: .regularExpression) != nil,
           let url = URL(string: "https://chatgpt.com/c/\(id)") { NSWorkspace.shared.open(url) }
        if type == "detail",let id=body["id"] as? String, id.range(of:"^[a-fA-F0-9-]{20,50}$",options:.regularExpression) != nil {runCollector(arguments:["detail",id],channel:"detail",id:id)}
        if type == "export",let text=body["text"] as? String, let name=body["name"] as? String {
            do {
                let folder=FileManager.default.urls(for:.downloadsDirectory,in:.userDomainMask)[0].appendingPathComponent("AI Usage",isDirectory:true)
                try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
                let formatter=DateFormatter();formatter.dateFormat="yyyy-MM-dd HH-mm-ss"
                let safeName=URL(fileURLWithPath:name).deletingPathExtension().lastPathComponent
                let url=folder.appendingPathComponent("\(safeName) \(formatter.string(from:Date())) \(UUID().uuidString.prefix(4)).csv")
                try text.write(to:url,atomically:true,encoding:.utf8)
                send(channel:"notice",value:["message":"CSV saved to Downloads/AI Usage."])
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {send(channel:"notice",value:["message":"Could not export CSV: \(error.localizedDescription)"])}
        }
        if type == "openChat",let id=body["id"] as? String,id.range(of:"^[a-fA-F0-9-]{20,50}$",options:.regularExpression) != nil,let url=URL(string:"codex://threads/\(id)"){NSWorkspace.shared.open(url)}
        if type == "officialUsage",let url=URL(string:"https://chatgpt.com/codex/settings/usage"){NSWorkspace.shared.open(url)}
        if type == "officialClaudeUsage",let url=URL(string:"https://claude.ai/settings/usage"){NSWorkspace.shared.open(url)}
    }
    private func chooseChatGPTExport() {
        guard !importingChatGPT else { return }
        importingChatGPT = true
        let panel = NSOpenPanel()
        panel.message = "Choose the ChatGPT data export ZIP or the conversation JSON files."
        panel.prompt = "Import"
        panel.allowedContentTypes = [.zip, .json]
        panel.allowsMultipleSelection = true
        panel.beginSheetModal(for: window) { response in
            guard response == .OK else { self.importingChatGPT = false; return }
            self.send(channel: "notice", value: ["message": "Reading ChatGPT export…"])
            self.runCollector(arguments: ["import-chatgpt"] + panel.urls.map(\.path), channel: "chatgptImport")
        }
    }
    private func chooseClaudeExport() {
        guard !importingChatGPT else { return }
        importingChatGPT = true
        let panel = NSOpenPanel()
        panel.message = "Choose the Claude data export ZIP (claude.ai Settings → Privacy → Export data) or its conversations.json."
        panel.prompt = "Import"
        panel.allowedContentTypes = [.zip, .json]
        panel.allowsMultipleSelection = true
        panel.beginSheetModal(for: window) { response in
            guard response == .OK else { self.importingChatGPT = false; return }
            self.send(channel: "notice", value: ["message": "Reading Claude export…"])
            self.runCollector(arguments: ["import-claude"] + panel.urls.map(\.path), channel: "claudeImport")
        }
    }
    private func runCollector(arguments:[String],channel:String,id:String?=nil){
        let nodePaths=["/opt/homebrew/bin/node","/usr/local/bin/node"]
        guard let node=nodePaths.first(where:{FileManager.default.isExecutableFile(atPath:$0)}),let script=assetURL?.appending(path:"collector.mjs").path else{finishCollector(channel);send(channel:channel,value:["error":"Node.js 24 or later and the bundled collector are required."]);return}
        let proc=Process();proc.executableURL=URL(fileURLWithPath:node);proc.arguments=["--disable-warning=ExperimentalWarning",script]+arguments
        let output=Pipe();proc.standardOutput=output;proc.standardError=FileHandle.nullDevice
        var env=ProcessInfo.processInfo.environment;env["TZ"]="America/New_York";proc.environment=env
        #if DEBUG
        if assetURL != Bundle.main.resourceURL {
            guard let offline = env["AI_USAGE_DATA_DIR"], !offline.isEmpty, env["NOCTAL_OFFLINE"] == "1" else { return }
        }
        #endif
        processes.append(proc)
        DispatchQueue.global(qos:.utility).async {
            do {try proc.run();let data=output.fileHandleForReading.readDataToEndOfFile();proc.waitUntilExit()
                // Keep multi-megabyte histories off the session timer's main thread.
                let parsed = (try? JSONSerialization.jsonObject(with:data)) as? [String:Any]
                let result = parsed
                    ?? ["error":"The collector returned no readable data. Try refreshing."]
                let summary = result["usageSummary"].flatMap { try? JSONSerialization.data(withJSONObject:$0) }
                let json = parsed == nil ? "" : String(decoding: data, as: UTF8.self)
                DispatchQueue.main.async {
                    self.finishCollector(channel)
                    self.processes.removeAll { $0 === proc }
                    if let summary, channel == "data" {
                        self.usageSummary = try? JSONDecoder().decode(UsageSummary.self, from:summary)
                    }
                    guard !json.isEmpty else {
                        self.send(channel:channel,value:["error":"No usage report returned. Try refreshing."],id:id)
                        return
                    }
                    self.web.callAsyncJavaScript("receiveNative({channel,value:JSON.parse(payload),id})",
                        arguments:["channel":channel,"payload":json,"id":id ?? ""],
                        in:nil, in:.page, completionHandler:nil)
                }
            } catch {DispatchQueue.main.async {self.finishCollector(channel);self.processes.removeAll{$0===proc};self.send(channel:channel,value:["error":error.localizedDescription],id:id)}}
        }
    }
    private func finishCollector(_ channel: String) {
        if channel == "data" { refreshing = false }
        if channel == "chatgptImport" || channel == "claudeImport" { importingChatGPT = false }
    }
    private func send(channel:String,value:[String:Any],id:String?=nil){
        if channel == "data" {
            if let raw = value["usageSummary"], let data = try? JSONSerialization.data(withJSONObject: raw),
               let summary = try? JSONDecoder().decode(UsageSummary.self, from: data) {
                usageSummary = summary
            }

        }
        var envelope:[String:Any]=["channel":channel,"value":value];if let id=id{envelope["id"]=id}
        guard let data=try? JSONSerialization.data(withJSONObject:envelope)else{return}
        let encoded=data.base64EncodedString()
        web.evaluateJavaScript("receiveNative(JSON.parse(new TextDecoder().decode(Uint8Array.from(atob('\(encoded)'), c => c.charCodeAt(0)))))",completionHandler:nil)
    }
}

struct QuotaSummary: NSViewRepresentable {
    let summary: UsageSummary?
    let busy: Bool
    func makeNSView(context: Context) -> NSView {
        UsageMenuContent.makeView(summary: summary, refreshing: busy)
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

private struct QuotaTitleBar: View {
    let manager: SessionManager
    let open: () -> Void
    var body: some View {
        HStack(spacing: 10) {
            Spacer()
            Image(systemName: manager.isActive ? "eye" : "eye.slash")
            Text(manager.isActive ? manager.remainingText : "Noctal is off")
                .font(.callout).lineLimit(1).truncationMode(.tail)
            Button("Sleep controls", action:open)
            Button { ChatsWindow.shared.show() } label: {
                Image(systemName:"bubble.left.and.text.bubble.right")
            }.help("Chats")
            Button { MacLink.shared.show() } label: {
                Image(systemName:"iphone")
            }.help("iPhone connection")
        }.controlSize(.small).padding(.trailing,8).frame(width:470,height:30)
    }
}
