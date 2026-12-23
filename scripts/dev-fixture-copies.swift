#!/usr/bin/env swift
// Development helper: writes a sequence of synthetic items to the general clipboard (one every 1.2 s)
// so capture can be exercised end to end. It replaces whatever is on the clipboard.
import AppKit

let pb = NSPasteboard.general
func settle() { Thread.sleep(forTimeInterval: 1.2) }
func write(_ items: [NSPasteboardItem]) { pb.clearContents(); pb.writeObjects(items); settle() }
func item(_ pairs: [(String, Data)]) -> NSPasteboardItem {
    let i = NSPasteboardItem()
    for (t, d) in pairs { i.setData(d, forType: .init(t)) }
    return i
}
let text = "public.utf8-plain-text"
write([item([(text, Data("Thanks for the update! Let's review the launch checklist on Thursday at 3 PM.".utf8))])])
write([item([(text, Data("আমার সোনার বাংলা, আমি তোমায় ভালোবাসি। Mixed — مرحبا — 你好 ✨👩🏽‍💻".utf8))])])
write([item([(text, Data("https://developer.apple.com/documentation/appkit/nspasteboard".utf8))])])
write([item([(text, Data("func greet(_ name: String) -> String {\n    return \"Hello, \\(name)!\"\n}".utf8))])])
write([item([(text, Data("Quarterly results".utf8)), ("public.rtf", Data(#"{\rtf1\ansi {\b Quarterly} results}"#.utf8))])])
// Synthetic secret with the confidential marker: must NOT be saved.
write([item([(text, Data("SYNTHETIC-CONCEALED-SECRET-1234".utf8)), ("org.nspasteboard.ConcealedType", Data())])])
let image = NSImage(size: NSSize(width: 800, height: 500), flipped: false) { r in
    NSGradient(starting: .systemOrange, ending: .systemPink)!.draw(in: r, angle: 30); return true
}
let png = NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!
write([item([("public.png", png)])])
pb.clearContents(); pb.writeObjects([URL(filePath: "/System/Applications/TextEdit.app") as NSURL, URL(filePath: "/tmp/does-not-exist-report.pdf") as NSURL]); settle()
write([item([(text, Data("Final item — copied last".utf8))])])
print("done")
