import Combine
import SwiftUI

extension Color {
    static let mine = Color(red: 1, green: 0.53, blue: 0.23), claude = Color(red: 0.63, green: 0.48, blue: 1)
}

struct Home: View {
    @ObservedObject var model: Model
    @State private var written = ""
    var body: some View {
        Group {
            if let call = model.call {
                InCall(call: call, face: call.face, mute: model.mute, look: model.look, unlock: model.unlock, change: { model.asking = true })
            }
            else if model.mac == nil { Pairing(message: model.message, found: model.pair, refused: model.blind) }
            else { Ready(message: model.message, busy: model.busy, call: { Task { await model.dial() } }, look: model.look, forget: model.forget) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        .alert("Password del Mac", isPresented: $model.asking) {
            SecureField("Password", text: $written)
            Button("Salva") { model.keep(written); written = "" }
            Button("Annulla", role: .cancel) { written = "" }
        } message: { Text("Resta solo in questo telefono, dietro Face ID: non va su iCloud e il Mac non la conserva.") }
        .alert(model.trouble ?? "", isPresented: Binding(get: { model.trouble != nil }, set: { if !$0 { model.trouble = nil } })) {}
    }
}

struct Pairing<Eye: View>: View {
    let message: String
    let eye: Eye
    var body: some View {
        VStack(spacing: 24) {
            Text("Abbina il tuo Mac").font(.title2.bold())
            eye.frame(width: 280, height: 280).background(Color(white: 0.1)).clipShape(.rect(cornerRadius: 28))
            Text(message.isEmpty ? "Sul Mac: menu di Voce › Chiama dal telefono…\nPoi inquadra il codice." : message)
                .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(minHeight: 90, alignment: .top)
        }
        .padding(28)
    }
}
extension Pairing where Eye == Scanner {
    init(message: String, found: @escaping (String) -> Void, refused: @escaping () -> Void) {
        self.init(message: message, eye: Scanner(found: found, refused: refused))
    }
}

// The seven bars of the icon (scripts/icon.swift).
struct Logo: View {
    private static let bars: [(CGFloat, Color)] = [
        (120, Color(red: 1, green: 0.47, blue: 0.21)), (292, Color(red: 1, green: 0.57, blue: 0.32)), (472, Color(red: 1, green: 0.71, blue: 0.46)),
        (216, Color(red: 1, green: 0.86, blue: 0.79)), (362, Color(red: 0.9, green: 0.73, blue: 0.99)), (232, Color(red: 0.74, green: 0.55, blue: 1)),
        (102, Color(red: 0.64, green: 0.44, blue: 1))]
    var body: some View {
        GeometryReader { box in
            let k = min(box.size.width / 540, box.size.height / 472)
            HStack(spacing: 27 * k) {
                ForEach(Self.bars.indices, id: \.self) { Capsule().fill(Self.bars[$0].1).frame(width: 54 * k, height: Self.bars[$0].0 * k) }
            }
            .frame(width: box.size.width, height: box.size.height)
        }
    }
}

struct Ready: View {
    let message: String, busy: Bool
    let call: () -> Void, look: () -> Void, forget: () -> Void
    @State private var sure = false
    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            Logo().frame(width: 150, height: 110)
            Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(minHeight: 70)
            Button(action: call) {
                Label("Chiama il Mac", systemImage: "phone.fill").font(.title3.weight(.semibold)).padding(.horizontal, 34).padding(.vertical, 18)
            }
            .foregroundStyle(.black).background(Color.mine, in: .capsule).opacity(busy ? 0.5 : 1).disabled(busy)
            Spacer()
            HStack(spacing: 28) {
                Button("Vedi il Mac", action: look)
                Button("Dimentica il Mac") { sure = true }
            }
            .font(.callout).foregroundStyle(.secondary)
        }
        .padding(28)
        .confirmationDialog("Per chiamare di nuovo servirà un altro codice.", isPresented: $sure, titleVisibility: .visible) {
            Button("Dimentica il Mac", role: .destructive, action: forget)
        }
    }
}

struct InCall: View {
    let call: Call?
    @State var face: Call.Face
    let mute: (Bool) -> Void, look: () -> Void, unlock: () -> Void, change: () -> Void
    @GestureState private var pressed = false
    @Environment(\.scenePhase) private var phase
    private var closed: Bool { face.muted && !face.holding }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Circle().fill(face.activity == "output" ? Color.claude : !closed && ["input", "ready"].contains(face.activity) ? .mine : .gray)
                    .frame(width: 10, height: 10).scaleEffect(1 + face.level * 1.2)
                Text(face.deaf ? "Riapro il microfono del telefono…" : closed && face.label == "In ascolto" ? "Muto" : face.label)
            }
            .font(.subheadline).padding(.vertical, 12)
            ScrollView { Said(rows: face.rows, partial: face.partial) }.defaultScrollAnchor(.bottom)
            if face.locked {
                if face.wrong { Button("Cambia la password", action: change).font(.callout).foregroundStyle(.secondary).padding(.bottom, 14) }
                Wide(text: face.opening ? "Sblocco il Mac…" : "Sblocca il Mac", icon: "lock.open.fill", on: false).onTapGesture(perform: unlock)
            }
            if face.stuck { Wide(text: "Apri una nuova sessione di Claude", on: false).onTapGesture { call?.newSession() } }
            if face.muted {
                Wide(text: "Tieni premuto e parla", on: face.holding)
                    .gesture(DragGesture(minimumDistance: 0).updating($pressed) { _, down, _ in down = true })
                    .onChange(of: pressed) { _, down in if down { call?.press() } else { call?.release() } }
                    .sensoryFeedback(.impact, trigger: face.holding)
            }
            HStack(alignment: .top, spacing: 30) {
                Round(icon: "mic.slash.fill", text: "Muto", fill: face.muted ? .white : Color(white: 0.16), ink: face.muted ? .black : .white) { mute(!face.muted) }
                Round(icon: "macbook", text: "Vedi il Mac", fill: Color(white: 0.16), ink: .white, press: look)
                Round(icon: "phone.down.fill", text: "Riaggancia", fill: Color(red: 0.9, green: 0.2, blue: 0.17), ink: .white) { call?.end() }
            }
            .padding(.vertical, 18)
        }
        // Locked or sent away with the finger still down: a screen that is not drawn does not say that it was lifted.
        .onChange(of: phase) { _, now in if now != .active { call?.release() } }
        .onReceive(call?.$face.eraseToAnyPublisher() ?? .init(Empty())) { face = $0 }
    }
}

struct Said: View {
    let rows: [Call.Row], partial: String
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(rows) { Words(who: $0.who, text: $0.text) }
            if !partial.isEmpty { Words(who: "Tu", text: partial).opacity(0.6) }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(20)
    }
}
private struct Words: View {
    let who: String, text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(who).font(.caption).foregroundStyle(who == "Tu" ? Color.mine : who.hasPrefix("Claude") ? .claude : .gray)
            Text(text).foregroundStyle(who == "Voce" ? .secondary : .primary).textSelection(.enabled)
        }
    }
}
private struct Wide: View {
    let text: String
    var icon: String?
    let on: Bool
    var body: some View {
        HStack(spacing: 10) {
            if let icon { Image(systemName: icon) }
            Text(text)
        }
        .font(.headline).foregroundStyle(on ? .black : .white).frame(maxWidth: .infinity).padding(.vertical, 22)
            .background(on ? Color.mine : Color(white: 0.17), in: .rect(cornerRadius: 18)).padding(.horizontal, 20).padding(.bottom, 12)
    }
}
private struct Round: View {
    let icon: String, text: String, fill: Color, ink: Color
    let press: () -> Void
    var body: some View {
        Button(action: press) {
            VStack(spacing: 7) {
                Image(systemName: icon).font(.title2).foregroundStyle(ink).frame(width: 66, height: 66).background(fill, in: .circle)
                Text(text).font(.caption).foregroundStyle(.gray)
            }
        }
        .buttonStyle(.plain).frame(minWidth: 84)
    }
}
