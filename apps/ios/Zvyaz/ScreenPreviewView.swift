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
            if model.hasNativeMacTools {
                HStack {Button{model.requestScreenPreview()}label:{Label(model.screenPreviewBusy ? L("Receiving…"):L("Take Screenshot"),systemImage:"camera.viewfinder")}.buttonStyle(.borderedProminent).disabled(!model.connected || model.screenPreviewBusy).accessibilityIdentifier("screen.preview.refresh");if model.screenPreviewBusy {Button(L("Cancel (alternate)")){model.cancelScreenPreview()}}}
                if let frame=model.screenPreviewFrame {
                    VStack(alignment:.leading,spacing:12) {
                        GeometryReader{geometry in ScrollView([.horizontal,.vertical]){Image(uiImage:frame.image).resizable().scaledToFit().frame(width:max(1,geometry.size.width)*scale).accessibilityLabel(L("Screenshot of the selected Mac’s main display"))}}.frame(height:270).clipShape(RoundedRectangle(cornerRadius:15))
                        HStack {Text(frame.captured,format:.dateTime.hour().minute().second());Spacer();Text("\(frame.width) × \(frame.height)")}.font(.caption.monospaced()).foregroundStyle(ZColor.muted)
                        HStack{Label(L("Zoom"),systemImage:"plus.magnifyingglass");Slider(value:$scale,in:1...3);Button(L("Reset")){scale=1}}.font(.caption)
                    }.modifier(ZPanel())
                }else{ZEmpty(symbol:"display",title:L("No Screenshot Yet"),detail:L("On your Mac, open ORIUM Host → Settings → Screen Preview. Turn it on and grant permission in macOS."))}
                if let error=model.screenPreviewError {ZFailure(message:error)}
                Text(L("Screenshots may include private windows and notifications. The image disappears when you leave this screen or background ORIUM. An indicator appears on your Mac.")).font(.caption).foregroundStyle(ZColor.muted)
            }else{ZEmpty(symbol:"display.trianglebadge.exclamationmark",title:L("Screen Preview Requires macOS"),detail:L("Linux requires a graphical session and a separate adapter. A headless server has no display to capture. Terminal and projects remain available."))}
        }.navigationTitle(L("Screen")).navigationBarTitleDisplayMode(.inline)
        .onDisappear{model.cancelScreenPreview()}
        .onChange(of:phase){_,value in if value != .active {model.cancelScreenPreview()}}
    }
}
