import SwiftUI

struct PocketDevTools: View {
    @ObservedObject var page: BrowserPageState
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Pocket DevTools").font(.headline)
                Spacer()
                Button("Снимок") { page.inspect?() }.disabled(!page.diagnosticsEnabled || page.loading)
                Button("Очистить") { page.clear?(); page.console = ""; page.summary = "" }
            }
            Toggle("Собирать консоль этой страницы", isOn: $page.diagnosticsEnabled)
            Text("Переключение перезагружает страницу. Консоль может содержать секреты сайта; хранится только в памяти, максимум 128 записей. Объекты не раскрываются.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Text(page.httpStatus.map { "HTTP \(String($0))" } ?? "HTTP: нет ответа")
                if let elapsed = page.loadMilliseconds { Text("Загрузка: \(String(elapsed)) мс") }
            }.font(.caption.monospaced())
            if !page.summary.isEmpty { Text(page.summary).font(.caption.monospaced()) }
            ScrollView { Text(page.console.isEmpty ? "Нет собранных сообщений. Включите сбор, затем нажмите «Снимок»." : page.console).font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 160)
            Text("Сводка DOM и viewport — данные страницы, не полный Safari Web Inspector. HTTP выше относится к навигации, не ко всем ресурсам.").font(.caption2).foregroundStyle(.secondary)
        }.padding(14).background(ZColor.surface)
    }
}

enum DevToolsScript {
    static let install = #"""
    (() => {
      const log = []; const limit = 128;
      function add(level, args) {
        const line = Array.from(args).slice(0,8).map(x => {
          const t = typeof x;
          return x === null ? 'null' : (t === 'string' || t === 'number' || t === 'boolean' || t === 'undefined' ? String(x).slice(0,512) : '['+t+']');
        }).join(' ').slice(0,512);
        log.push(level + ': ' + line); if(log.length > limit) log.shift();
      }
      for(const level of ['log','warn','error']) {
        const original = console[level].bind(console);
        console[level] = (...args) => { add(level,args); original(...args); };
      }
      addEventListener('error', e => add('exception',[e.message]));
      addEventListener('unhandledrejection', () => add('rejection',['Unhandled promise rejection (payload omitted)']));
      Object.defineProperty(window,'__zvyazDevToolsSnapshot',{configurable:true,value:() => ({
        console: log.slice(-128).join('\n').slice(0,65536),
        summary: 'Viewport '+innerWidth+' × '+innerHeight+' · DOM '+document.getElementsByTagName('*').length+' elements'
      })});
      Object.defineProperty(window,'__zvyazDevToolsClear',{configurable:true,value:() => {log.length=0;}});
    })();
    """#
}
