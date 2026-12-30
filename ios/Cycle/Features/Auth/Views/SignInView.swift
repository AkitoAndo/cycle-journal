//
//  SignInView.swift
//  CycleJournal
//

import AuthenticationServices
import SwiftUI

struct SignInView: View {
    @EnvironmentObject var authStore: AuthStore

    var onBack:(()->Void)?
    var body:some View {
        GeometryReader { geo in
            ScrollView {
                VStack(spacing:20){
                    if let onBack {
                        Button(action:onBack){
                            Image(systemName:"chevron.left").frame(width:44,height:44)
                                .background(.thinMaterial,in:Circle())
                        }.accessibilityLabel("戻る").frame(maxWidth:.infinity,alignment:.leading)
                    }
                    Spacer(minLength:20)
                    TreowAppIcon(size:88)
                    GuidedText(text:"サインインして、書き始める",delay:180).font(.title2.bold()).multilineTextAlignment(.center)
                    GuidedText(text:"記録を保存して、ほかの端末でも読み返せます。",delay:1000)
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Spacer(minLength:32)
                    if let error=authStore.error { Text(error).foregroundStyle(.red).font(.footnote) }
                    if authStore.isLoading { ProgressView() }
                    VStack(spacing:12){appleSignInButton;googleSignInButton}
                }.padding(24).frame(minHeight:geo.size.height)
            }.scrollBounceBehavior(.basedOnSize)
        }.background {TreowBackdrop()}.environment(\.colorScheme,.dark).preferredColorScheme(.dark).foregroundStyle(.white)
    }

    private var appleSignInButton: some View {
        SignInWithAppleButton(.signIn) { request in
            request.requestedScopes = [.fullName, .email]
        } onCompletion: { result in
            Task { await authStore.handleAppleAuthorization(result) }
        }
        .signInWithAppleButtonStyle(.white)
        .frame(height: 50)
        .clipShape(Capsule())

        .disabled(authStore.isLoading)
        .opacity(authStore.isLoading ? 0.6 : 1.0)
    }

    private var googleSignInButton: some View {
        Button(action: { authStore.signInWithGoogle() }) {
            HStack(spacing: 8) {
                Image(systemName: "g.circle.fill")
                    .font(DesignSystem.Fonts.sectionTitle)
                Text("Googleでサインイン")
                    .font(DesignSystem.Fonts.button)
            }
            .foregroundColor(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(.thinMaterial)
            .clipShape(Capsule())
        }

        .disabled(authStore.isLoading)
        .opacity(authStore.isLoading ? 0.6 : 1.0)
    }
}

#Preview {
    SignInView()
        .environmentObject(AuthStore())
}
