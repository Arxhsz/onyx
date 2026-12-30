// Copied from the iPhone app by sync_ios.py. Change it there, not here.
import SwiftUI

struct SignInView: View {
    let setup: Bool
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme
    @State private var code = ""
    @State private var passcode = ""
    @State private var problem = ""
    @State private var busy = false
    @State private var address = ""
    @State private var elsewhere = Store.address.isEmpty

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Text("Onyx").font(.largeTitle.bold())
            Text(elsewhere ? "Enter the address that the setup page shows on the computer with Onyx." : setup ? "Enter the setup code from your PC, then choose a passcode." : "Enter your passcode.")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.bottom, 12)
            if elsewhere { TextField("https://name.something.ts.net", text: $address).autocorrectionDisabled().field().onSubmit(go) }
            else if setup { TextField("Setup code", text: $code).autocorrectionDisabled().field() }
            if !elsewhere { SecureField(setup ? "New passcode (8 or more)" : "Passcode", text: $passcode).field().onSubmit(go) }
            Button(action: go) {
                Group { if busy { OnyxSpinner() } else { Text("Continue").fontWeight(.semibold) } }
                    .frame(maxWidth: .infinity).frame(height: 50)
            }
            .background(theme.accent, in: .capsule)
            .foregroundStyle(.black)
            .disabled(busy || (elsewhere ? address : passcode).isEmpty)
            Text(problem).font(.footnote).foregroundStyle(Color.warn).multilineTextAlignment(.center)
            if !Store.address.isEmpty { Button(elsewhere ? "Back" : "Another computer") { elsewhere.toggle(); problem = "" }.font(.footnote).foregroundStyle(.secondary).buttonStyle(.plain) }
            Spacer()
            Spacer()
        }
        .frame(width: 340).buttonStyle(.plain).textFieldStyle(.plain)
        .frame(maxWidth: 440)
    }

    private func go() {
        busy = true
        Task {
            if elsewhere {
                problem = await store.use(address) ?? ""
                if problem.isEmpty { elsewhere = false }
            } else { problem = await store.signIn(code: code, passcode: passcode) ?? "" }
            busy = false
        }
    }
}

private extension View {
    func field() -> some View { padding(.horizontal, 20).frame(height: 50).background(Color.raised, in: .capsule) }
}
