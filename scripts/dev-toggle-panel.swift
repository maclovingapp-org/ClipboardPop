#!/usr/bin/env swift
// Test helper for an instance running with --ephemeral:
//   dev-toggle-panel [bundle-id] [togglePanel|pasteFirst]
// togglePanel opens/closes the panel as the shortcut would; pasteFirst opens it and pastes the first item.
import Foundation
let args = Array(CommandLine.arguments.dropFirst())
let id = args.first ?? "com.macloving.clipboardpop.debug"
let action = args.count > 1 ? args[1] : "togglePanel"
DistributedNotificationCenter.default().postNotificationName(Notification.Name("\(id).test.\(action)"), object: nil, userInfo: nil, deliverImmediately: true)
