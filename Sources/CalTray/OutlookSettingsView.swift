import SwiftUI

/// Outlook connection for CalTray only: Outlook on the web in a CalTray window, or Microsoft Graph through
/// an app registration the user provides.
struct OutlookSettingsView: View {
    @ObservedObject var outlook: OutlookCalendar
    @ObservedObject var web: OutlookWeb
    let onDone: () -> Void
    @AppStorage(SSOKeychain.itemNameKey) private var ssoItemName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "envelope.badge.shield.half.filled")
                    .font(.title2)
                    .foregroundStyle(Color(.sRGB, red: 0.0, green: 0.47, blue: 0.83))
                Text("Outlook Calendar")
                    .font(.headline)
                Spacer()
                Button("Done", action: onDone)
                    .keyboardShortcut(.defaultAction)
            }

            webSection

            Divider()

            DisclosureGroup("Use an app registration instead (Microsoft Graph)") {
                VStack(alignment: .leading, spacing: 8) {
                    if outlook.isSignedIn {
                        signedIn
                    } else {
                        signedOut
                    }
                }
                .padding(.top, 6)
            }
            .font(.caption)

            if let error = outlook.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(16)
    }

    private var webSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Outlook on the web")
                .font(.subheadline.weight(.semibold))
            switch web.state {
            case .disconnected, .signingIn:
                Text("Sign in with your user name, password and MFA in a CalTray window. The session stays in CalTray only; nothing is added to macOS or Calendar.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button(web.state == .signingIn ? "Signing In…" : "Sign In…") { web.signIn() }
                        .disabled(web.state == .signingIn)
                }
            case .connected, .needsSignIn:
                Label(web.state == .connected ? "Connected" : "Sign-in needed",
                      systemImage: web.state == .connected ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(web.state == .connected ? Color.green : Color.orange)
                Text(webStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    if web.state == .needsSignIn {
                        Button("Sign In…") { web.signIn() }
                    } else {
                        Button("Sync Now") { web.refresh() }
                            .disabled(web.isSyncing)
                    }
                    Button("Disconnect", role: .destructive) { web.disconnect() }
                }
            }
            field("Keychain item for the SSO password", text: $ssoItemName, prompt: "Item name")
            Text(ssoItemStatus)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var ssoItemStatus: String {
        guard SSOKeychain.itemName != nil else {
            return "Name a Keychain item to save the password you sign in with. When the session expires, CalTray then signs in again with it."
        }
        if let account = SSOKeychain.account() { return "Signs in again automatically as \(account)." }
        return "No item with this name yet: it is created at the next sign-in."
    }

    private var webStatus: String {
        if let status = web.status { return status }
        if web.isSyncing { return "Syncing…" }
        guard let lastSync = web.lastSync else { return "Waiting for the first sync…" }
        return "Synced \(lastSync.formatted(date: .omitted, time: .shortened))"
    }

    private var signedIn: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(outlook.username ?? "Signed in", systemImage: "person.crop.circle.badge.checkmark")
                .font(.callout)
            Text(status)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Button("Sync Now") { outlook.refresh() }
                    .disabled(outlook.isSyncing)
                Button("Sign Out", role: .destructive) { outlook.signOut() }
            }
        }
    }

    private var status: String {
        if outlook.isSyncing { return "Syncing…" }
        let count = outlook.calendars.count
        let calendars = count == 1 ? "1 calendar" : "\(count) calendars"
        guard let lastSync = outlook.lastSync else { return calendars }
        return "\(calendars) · synced \(lastSync.formatted(date: .omitted, time: .shortened))"
    }

    private var signedOut: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("CalTray signs in to Microsoft 365 itself. Nothing is added to macOS or Calendar.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            field("Application (client) ID", text: $outlook.clientID, prompt: "00000000-0000-0000-0000-000000000000")
            field("Directory (tenant) ID", text: $outlook.tenant, prompt: "organizations")
            HStack {
                if outlook.isSigningIn {
                    ProgressView().controlSize(.small)
                    Text("Waiting for the browser…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { outlook.cancelSignIn() }
                } else {
                    Spacer()
                    Button("Sign In with Microsoft") { outlook.signIn() }
                        .disabled(outlook.clientID.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            DisclosureGroup("App registration") {
                Text("""
                In Microsoft Entra admin center › App registrations › New registration:
                • Platform: Mobile and desktop applications, redirect URI http://localhost
                • API permissions: Microsoft Graph › Delegated › Calendars.Read
                Copy the Application (client) ID and Directory (tenant) ID here.
                """)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(.top, 4)
            }
            .font(.caption)
        }
    }

    private func field(_ title: String, text: Binding<String>, prompt: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption.weight(.medium))
            TextField(title, text: text, prompt: Text(prompt))
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .font(.system(.caption, design: .monospaced))
        }
    }
}
