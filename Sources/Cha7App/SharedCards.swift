//
// The bubble of a shared contact and the bubble of a shared place.
//
// A contact is a key and a name: the card shows the name, the word
// "Contact", and the key there to be copied. Nobody is added without a
// tap on "Add", and a contact of mine offers the chat with them instead
// (the web's §card§).
//
// A place is one reading of where the sender's device was: the
// coordinates as text, and a link to a maps app. No map is drawn and
// nothing is loaded from anywhere: only a tap hands the numbers over
// (the web's §loc§).

import AppKit
import SwiftUI
import Cha7Core

/// A contact shared in a chat.
struct SharedContactCard: View {
    let card: Payload.CardInfo

    @EnvironmentObject private var model: AppModel
    /// The photo of the contact, once it is decoded (the web's `Avatar`).
    @State private var photo: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                picture
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.cardName(card))
                        .font(Cha7Type.bodyMedium)
                        .foregroundStyle(Cha7Palette.text)
                    Text("Contact")
                        .font(Cha7Type.note)
                        .foregroundStyle(Cha7Palette.muted)
                }
                Spacer(minLength: 0)
                action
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
        // The photo is read away from the log: a list of messages is never
        // stopped by a picture (the web's `avUrls`).
        .task(id: photoSource) {
            photo = await AppModel.avatarPhotos.photo(of: card.pub, source: photoSource)
        }
    }

    /// The picture of the card: the photo of the contact when this device has
    /// one, and the web's icon when it has not.
    @ViewBuilder
    private var picture: some View {
        if let photo {
            // The photo of a contact, cropped in the circle (the web's
            // `object-fit: cover` in a round box).
            Image(nsImage: photo)
                .resizable()
                .scaledToFill()
                .frame(width: 32, height: 32)
                .clipShape(Circle())
        } else {
            FaIcon("contact", size: 16)
                .foregroundStyle(Cha7Palette.accent)
        }
    }

    /// The photo of this contact, when this device has one: only a contact of
    /// mine has a photo here (the web's `avatarUrl`).
    private var photoSource: String? {
        guard kind == .openChat else { return nil }
        return model.avatar(of: card.pub)
    }

    /// What the card offers (the web's card): "Add" for someone who is not a
    /// contact of mine, "Open chat" for one who is, and the words "You" and
    /// "Blocked" for my own card and for someone I blocked.
    @ViewBuilder
    private var action: some View {
        switch kind {
        case .you:
            Text("You")
                .font(Cha7Type.note)
                .foregroundStyle(Cha7Palette.muted)
        case .blocked:
            Text("Blocked")
                .font(Cha7Type.note)
                .foregroundStyle(Cha7Palette.muted)
        case .openChat:
            Button {
                model.openChat(with: card.pub)
            } label: {
                Text("Open chat")
                    .font(Cha7Type.smallMedium)
                    .foregroundStyle(Cha7Palette.text)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .overlay(RoundedRectangle(cornerRadius: Cha7Metrics.tagRadius, style: .continuous)
                        .strokeBorder(Cha7Palette.border, lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .help("Open the chat with this contact")
        case .add:
            Button {
                Task { await model.addSharedContact(pub: card.pub, name: card.name) }
            } label: {
                Text("Add")
                    .font(Cha7Type.smallMedium)
                    .foregroundStyle(Cha7Palette.accentInk)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: Cha7Metrics.tagRadius, style: .continuous)
                        .fill(Cha7Palette.accent))
            }
            .buttonStyle(.plain)
            .help("Add this contact")
        }
    }

    /// What the card offers, worked out once (the web's own order).
    private var kind: MessageActions.ContactAction {
        MessageActions.contactAction(pub: card.pub, myPub: model.myPub,
                                     status: model.contactRecord(card.pub)?.status)
    }
}

/// A place shared in a chat.
struct SharedPlaceCard: View {
    let place: Payload.LocInfo

    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                FaIcon("location", size: 12.8)
                    .foregroundStyle(Cha7Palette.accent)
                Text(coords)
                    .font(Cha7Type.bodyMedium.monospacedDigit())
                    .foregroundStyle(Cha7Palette.text)
            }
            Text(accuracy)
                .font(Cha7Type.note)
                .foregroundStyle(Cha7Palette.muted)
            // Only a tap hands the numbers over: nothing is loaded here.
            HStack(spacing: 12) {
                Link(destination: mapsURL) {
                    Text("Open in Apple Maps")
                        .font(Cha7Type.note)
                }
                // The coordinates as they are shown, on the pasteboard (the
                // web's `copyCoords`).
                Button {
                    model.copyCoordinates(place)
                } label: {
                    Text("Copy coordinates")
                        .font(Cha7Type.note)
                        .foregroundStyle(Cha7Palette.accent)
                }
                .buttonStyle(.plain)
                .help("Copy the coordinates")
            }
        }
        .padding(.vertical, 2)
    }

    /// "60.16952, 24.93545": always five decimals, a dot, no thousands
    /// marks. The same text goes to the pasteboard (the web's `coordsText`).
    private var coords: String {
        MessageActions.coordinatesText(place)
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
