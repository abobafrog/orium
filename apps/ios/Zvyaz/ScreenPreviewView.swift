import SwiftUI
import ImageIO
import UniformTypeIdentifiers

struct ScreenPreviewFrame {
    let image:UIImage
    let captured:Date
    let width:Int
    let height:Int
    static func parse(_ text:String)->Self? {
        guard text.utf8.count<=49152,let bytes=text.data(using:.utf8),let packet=try? JSONSerialization.jsonObject(with:bytes) as? [String:Any],packet["version"] as? Int == 1,packet["error"] == nil,let width=packet["width"] as? Int,let height=packet["height"] as? Int,(1...960).contains(width),(1...960).contains(height),let timestamp=packet["timestamp_ms"] as? UInt64,timestamp>0,let encoded=packet["jpeg"] as? String,encoded.utf8.count<=43692,let data=Data(base64Encoded:encoded),data.count<=32768,let source=CGImageSourceCreateWithData(data as CFData,[kCGImageSourceShouldCache:false] as CFDictionary),CGImageSourceGetType(source)==UTType.jpeg.identifier as CFString,let properties=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],properties[kCGImagePropertyPixelWidth] as? Int == width,properties[kCGImagePropertyPixelHeight] as? Int == height,let image=CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceThumbnailMaxPixelSize:960,kCGImageSourceCreateThumbnailWithTransform:true] as CFDictionary) else {return nil}
        return Self(image:UIImage(cgImage:image),captured:Date(timeIntervalSince1970:Double(timestamp)/1000),width:width,height:height)
    }
}
struct ScreenPreviewView:View {
    @ObservedObject var model:ConnectionModel
    @Environment(\.scenePhase) private var phase
    @State private var scale:CGFloat=1
    var body:some View {
        ZPage {
            ZHero(eyebrow:"SCREEN PREVIEW",title:"Экран",detail:model.displayName+" · снимок по запросу",symbol:"display",color:.cyan)
            if model.hasNativeMacTools {
                HStack {Button{model.requestScreenPreview()}label:{Label(model.screenPreviewBusy ? "Получение…":"Обновить снимок",systemImage:"camera.viewfinder")}.buttonStyle(.borderedProminent).disabled(!model.connected || model.screenPreviewBusy).accessibilityIdentifier("screen.preview.refresh");if model.screenPreviewBusy {Button("Отмена"){model.cancelScreenPreview()}}}
                if let frame=model.screenPreviewFrame {
                    VStack(alignment:.leading,spacing:12) {
                        GeometryReader{geometry in ScrollView([.horizontal,.vertical]){Image(uiImage:frame.image).resizable().scaledToFit().frame(width:max(1,geometry.size.width)*scale).accessibilityLabel("Снимок основного дисплея выбранного Mac")}}.frame(height:270).clipShape(RoundedRectangle(cornerRadius:15))
                        HStack {Text(frame.captured,format:.dateTime.hour().minute().second());Spacer();Text("\(frame.width) × \(frame.height)")}.font(.caption.monospaced()).foregroundStyle(ZColor.muted)
                        HStack{Label("Масштаб",systemImage:"plus.magnifyingglass");Slider(value:$scale,in:1...3);Button("Сброс"){scale=1}}.font(.caption)
                    }.modifier(ZPanel())
                }else{ZEmpty(symbol:"display",title:"Экран ещё не получен",detail:"На Mac откройте ORIUM Host → Настройки → Предпросмотр экрана. Включите функцию и самостоятельно подтвердите разрешение macOS.")}
                if let error=model.screenPreviewError {ZFailure(message:error)}
                Text("Это отдельный снимок, не видеотрансляция. Он может содержать личные окна и уведомления. Изображение не сохраняется автоматически и удаляется из памяти при закрытии экрана или уходе в фон. На Mac показывается индикатор снимка.").font(.caption).foregroundStyle(ZColor.muted)
                Text("Управление мышью, клавиатурой, жестами и VNC/RFB ещё не реализовано.").font(.caption).foregroundStyle(ZColor.muted)
            }else{ZEmpty(symbol:"display.trianglebadge.exclamationmark",title:"Предпросмотр пока доступен для macOS",detail:"Для Linux требуется графический сеанс и отдельный адаптер. На сервере без рабочего стола получать изображение неоткуда. Терминал и проекты продолжают работать.")}
        }.navigationTitle("Экран").navigationBarTitleDisplayMode(.inline)
        .onDisappear{model.cancelScreenPreview()}
        .onChange(of:phase){_,value in if value != .active {model.cancelScreenPreview()}}
    }
}
