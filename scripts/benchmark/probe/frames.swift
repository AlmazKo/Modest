import AppKit
import ScreenCaptureKit
import CoreMedia
import CoreVideo
class Sink:NSObject, SCStreamOutput {
 func stream(_ stream: SCStream,didOutputSampleBuffer sample: CMSampleBuffer,of type:SCStreamOutputType) {
  guard let b=sample.imageBuffer else{return}
  guard let aa = CMSampleBufferGetSampleAttachmentsArray(sample,createIfNecessary:false) as? [[SCStreamFrameInfo:Any]],let a=aa.first, let raw=a[.status] as? Int,raw==SCFrameStatus.complete.rawValue else{return}
  let clock=sample.presentationTimeStamp.seconds
  CVPixelBufferLockBaseAddress(b,.readOnly);defer{CVPixelBufferUnlockBaseAddress(b,.readOnly)}
  guard let ptr=CVPixelBufferGetBaseAddress(b)?.assumingMemoryBound(to:UInt8.self) else{return}
  let stride=CVPixelBufferGetBytesPerRow(b)
  var cells=[Int](repeating:0,count:120)
  for y in 0..<120 {for x in 1..<240 {
   let j=y*stride+4*x, delta=abs(Int(ptr[j+1])-Int(ptr[j-4+1]))
   if delta>24 { cells[(y/12)*12+x/20]+=1 }
  }}
  print(String(clock)+" "+cells.map(String.init).joined(separator:","));fflush(stdout)
 }
}
@main struct Runner {
 static func main() async throws {
  let sc=try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true)
  let args = CommandLine.arguments
  guard args.count == 3, let x = Double(args[1]), let y = Double(args[2]) else {
   fatalError("Usage: frames X Y (global display coordinates, in points)")
  }
  let region = CGRect(x:x,y:y,width:240,height:120)
  guard let d=sc.displays.first(where:{$0.frame.contains(region)}) else { fatalError("Select a region on one display") }
  let conf=SCStreamConfiguration()
  conf.sourceRect=CGRect(x:x-d.frame.minX,y:y-d.frame.minY,width:240,height:120);conf.width=240;conf.height=120
  conf.minimumFrameInterval=CMTime(value:1,timescale:120);conf.showsCursor=false;conf.pixelFormat=kCVPixelFormatType_32BGRA
  let stream=SCStream(filter:SCContentFilter(display:d,excludingWindows:[]),configuration:conf,delegate:nil)
  let sink=Sink();try stream.addStreamOutput(sink,type:.screen,sampleHandlerQueue:DispatchQueue(label:"frame"))
  try await stream.startCapture();try await Task.sleep(nanoseconds:3_600_000_000_000);try await stream.stopCapture()
 }
}
