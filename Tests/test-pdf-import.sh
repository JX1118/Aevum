#!/bin/bash
# Compile the production reader with a generated PDFKit fixture on macOS.
set -euo pipefail
cd "$(dirname "$0")/.."
d=$(mktemp -d /tmp/aevum-pdf-tests.XXXXXX)
trap 'rm -rf "$d"' EXIT
export AEVUM_PDF_TEST_ROOT="$d"
{
echo 'import AppKit'
sed -n '1,/^struct Period:/{ /^struct Period:/!p; }' Aevum/Models/ScheduleItem.swift
sed -n '/^enum ScheduleIssue:/,/^}/p' Aevum/Services/AevumModel.swift
echo 'extension String {'
grep 'var cleaned:' Aevum/Views/Editors.swift
echo '}'
sed '/    func fits(_ term:/,$d' Aevum/Services/TimetablePDF.swift
echo '}'
cat <<'SWIFT'
let root = URL(fileURLWithPath:ProcessInfo.processInfo.environment["AEVUM_PDF_TEST_ROOT"]!)
func checkBad(_ name:String,_ content:Data,_ text:String) throws {
 let url=root.appendingPathComponent(name)
 try content.write(to:url)
 do { _ = try TimetablePDF.read(url); throw NSError(domain:"accepted bad input",code:1) }
 catch let issue as ScheduleIssue {
   print(issue.localizedDescription)
   guard issue.localizedDescription.contains(text) else {exit(2)}
 }
}
try checkBad("empty.pdf",Data(),"为空")
try checkBad("fake.pdf",Data("<html>error</html>".utf8),"有效 PDF")
try checkBad("large.pdf",Data(repeating:65,count:25_000_001),"25 MB")
let file=root.appendingPathComponent("课表.PDF")
var box=CGRect(x:0,y:0,width:1400,height:720)
let pdf=CGContext(file as CFURL,mediaBox:&box,nil)!
pdf.beginPDFPage(nil)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current=NSGraphicsContext(cgContext:pdf,flipped:false)
func draw(_ str:String,_ x:CGFloat,_ y:CGFloat){
(str as NSString).draw(at:CGPoint(x:x,y:y),withAttributes:[.font:NSFont.systemFont(ofSize:12),.foregroundColor:NSColor.black])
}
for i in 0..<7 {draw("星期"+SchoolCalendar.weekdays[i],CGFloat(80+i*200),670)}
for (j,str) in ["大学英语","(1-2节)","1-16周/校区:长清/","场地:一教302/教师:老师/"].enumerated(){draw(str,20,600-CGFloat(j)*22)}
NSGraphicsContext.restoreGraphicsState()
pdf.endPDFPage()
pdf.closePDF()
let raw = try Data(contentsOf:file)
let pasted = try TimetablePDF.stagePaste(file)
defer { try? FileManager.default.removeItem(at: pasted) }
try FileManager.default.removeItem(at: file)
let restored = try await TimetablePDF.load(pasted)
precondition(restored.records.first?.room == "一教302")
print("PASS pasted copy remains readable after provider cleanup")
for name in ["课表.PDF","课表", "课表.pdf","课表.pdf"]{
 let url=root.appendingPathComponent(name)
 try raw.write(to:url)
 do {
 let result=try await TimetablePDF.load(url)
 guard result.records.count==1,let first=result.records.first,first.title=="大学英语",first.weekday==1,first.weeks.count==16,first.room=="一教302" else {print(result.records);exit(3)}
 print("PASS",name,first.title,first.room)
 } catch {print(error.localizedDescription);exit(4)}
}
SWIFT
} >"$d/test.swift"
swift -module-cache-path "$d/cache" "$d/test.swift"
