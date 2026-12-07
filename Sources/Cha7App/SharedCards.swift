// The bubble of a shared contact and the bubble of a shared place.
//
// A contact is a key and a name: the card shows the name, and the key is
// there to be copied (the web's §card§).
//
// A place is one reading of where the sender's device was: the
// coordinates as text, and a link to a maps app. No map is drawn and
// nothing is loaded from anywhere: only a tap hands the numbers over
// (the web's §loc§).

import SwiftUI
import Cha7Core

/// A contact shared in a chat.
struct SharedContactCard: View {
    let card: Payload.CardInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "person.crop.circle")
                    .font(Cha7Type.bodyMedium)
                    .foregroundStyle(Cha7Palette.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(card.name.isEmpty ? "Contact" : card.name)
                        .font(Cha7Type.bodyMedium)
                        .foregroundStyle(Cha7Palette.text)
                    Text("cha7 contact")
                        .font(Cha7Type.note)
                        .foregroundStyle(Cha7Palette.muted)
                }
                Spacer(minLength: 0)
            }
            // The key, selectable: a person may want to copy it.
            Text(card.pub)
                .font(Cha7Type.small.monospaced())
                .foregroundStyle(Cha7Palette.muted)
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.vertical, 2)
    }
}

/// A place shared in a chat.
struct SharedPlaceCard: View {
    let place: Payload.LocInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "mappin.and.ellipse")
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.accent)
                Text(coords)
                    .font(Cha7Type.bodyMedium.monospacedDigit())
                    .foregroundStyle(Cha7Palette.text)
            }
            Text(accuracy)
                .font(Cha7Type.note)
                .foregroundStyle(Cha7Palette.muted)
            // Only a tap hands the numbers over: nothing is loaded here.
            Link(destination: mapsURL) {
                Text("Open in Apple Maps")
                    .font(Cha7Type.note)
            }
        }
        .padding(.vertical, 2)
    }

    /// "60.16952, 24.93545": always five decimals, a dot, no thousands
    /// marks.
    private var coords: String {
        String(format: "%.5f, %.5f", place.lat, place.lon)
    }

    /// How far off the sender's device said it may be.
    private var accuracy: String {
        let acc = place.acc
        if acc >= Cha7Protocol.maxLocAcc { return "accuracy unknown" }
        if acc < 1000 { return "accurate to about \(max(1, Int(acc))) m" }
        if acc < 10_000 {
            let km = String(format: "%.1f", acc / 1000).replacingOccurrences(of: ".0", with: "")
            return "accurate to about \(km) km"
        }
        return "accurate to about \(Int((acc / 1000).rounded())) km"
    }

    /// The link that opens a maps app (the web's §mapsLink§, Apple target).
    private var mapsURL: URL {
        let at = String(format: "%.5f,%.5f", place.lat, place.lon)
        return URL(string: "https://maps.apple.com/?ll=\(at)&q=\(at)") ?? URL(string: "https://maps.apple.com")!
    }
}