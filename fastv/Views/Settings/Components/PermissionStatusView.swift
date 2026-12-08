//
//  PermissionStatusView.swift
//  fastv
//
//  Created by rocky on 2025/11/19.
//

import SwiftUI
import AVFoundation
import AppKit

/// 权限状态视图
struct PermissionStatusView: View {
    @State private var microphoneStatus: AVAuthorizationStatus = .notDetermined
    @State private var accessibilityStatus: Bool = false
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // 麦克风权限状态
            HStack(spacing: 8) {
                Image(systemName: microphoneStatus == .authorized ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .foregroundStyle(microphoneStatus == .authorized ? .green : .red)
                
                Text(NSLocalizedString("permission.microphone", comment: ""))
                    .font(.system(size: 12))
                
                Spacer()
                
                Text(statusText(for: microphoneStatus))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                
                if microphoneStatus != .authorized {
                    HStack(spacing: 8) {
                        Button(NSLocalizedString("permission.request", comment: "")) {
                            requestMicrophonePermission()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .font(.system(size: 11))
                        
                        Button(NSLocalizedString("permission.openSettings", comment: "")) {
                            openSystemSettings(for: .microphone)
                        }
                        .buttonStyle(.borderless)
                        .font(.system(size: 11))
                    }
                }
            }
            
            // 辅助功能权限状态
            HStack(spacing: 8) {
                Image(systemName: accessibilityStatus ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .foregroundStyle(accessibilityStatus ? .green : .red)
                
                Text(NSLocalizedString("permission.accessibility", comment: ""))
                    .font(.system(size: 12))
                
                Spacer()
                
                Text(NSLocalizedString(accessibilityStatus ? "permission.granted" : "permission.notAuthorized", comment: ""))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                
                if !accessibilityStatus {
                    Button(NSLocalizedString("permission.openSettings", comment: "")) {
                        openSystemSettings(for: .accessibility)
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11))
                }
            }
        }
        .padding(.vertical, 4)
        .onAppear {
            checkPermissions()
        }
    }
    
    private func checkPermissions() {
        // 检查麦克风权限
        microphoneStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        
        // 检查辅助功能权限
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: false]
        accessibilityStatus = AXIsProcessTrustedWithOptions(options as CFDictionary)
    }
    
    private func requestMicrophonePermission() {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        
        switch status {
        case .notDetermined:
            // 请求权限
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                DispatchQueue.main.async {
                    self.checkPermissions()
                }
            }
        case .denied, .restricted:
            // 权限被拒绝，打开系统设置
            openSystemSettings(for: .microphone)
        case .authorized:
            // 已授权，无需操作
            break
        @unknown default:
            break
        }
    }
    
    private func statusText(for status: AVAuthorizationStatus) -> String {
        switch status {
        case .authorized:
            return NSLocalizedString("permission.granted", comment: "")
        case .notDetermined:
            return NSLocalizedString("permission.notRequested", comment: "")
        case .denied:
            return NSLocalizedString("permission.denied", comment: "")
        case .restricted:
            return NSLocalizedString("permission.restricted", comment: "")
        @unknown default:
            return NSLocalizedString("permission.unknown", comment: "")
        }
    }
    
    private func openSystemSettings(for permission: PermissionType) {
        switch permission {
        case .microphone:
            // 打开系统设置中的麦克风权限页面
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                NSWorkspace.shared.open(url)
            }
        case .accessibility:
            // 打开系统设置中的辅助功能权限页面
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
        }
    }
    
    enum PermissionType {
        case microphone
        case accessibility
    }
}

