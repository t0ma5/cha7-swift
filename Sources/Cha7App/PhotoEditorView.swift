// The photo editor, on screen: crop, rotate, and hide a rectangle.
//
// The port of the web client's `components/PhotoEditor.svelte`: the same
// three tools, the same order, the same words, and the same rule — the
// steps are a list, and Undo draws them again from the untouched picture.
//
// The geometry is the core's (`PhotoEdit`); the drawing is ImageIO's
// (`PhotoDraw`).

import AppKit
import SwiftUI
import Cha7Core

/// The editor of a photo that is about to be sent.
struct PhotoEditorView: View {
    /// The picture as it was picked.
    let source: Data
    /// The steps done so far (a second visit goes on from here).
    var initial: [EditStep] = []
    /// A profile photo is being made: a square part of the picture only.
    var avatar: Bool = false
    /// The edited picture, encoded, and the steps that made it.
    var onDone: (Data, [EditStep]) -> Void = { _, _ in }
    /// A profile photo: the square, encoded (the avatar's own callback).
    var onAvatar: ((EncodedAvatar) -> Void)? = nil
    /// The editor goes away and nothing changes.
    var onCancel: () -> Void

    /// The picture, untouched: what Undo and Reset draw from.
    @State private var base: CGImage?
    /// The picture with the steps on it.
    @State private var view: CGImage?
    /// The size of the picture, in pixels.
    @State private var dims: (w: Int, h: Int) = (1, 1)
    /// Whether the picture is open.
    @State private var ready = false
    /// The words, when something went wrong.
    @State private var error: String?

    /// The steps done so far.
    @State private var steps: [EditStep] = []
    /// Something was done in this visit.
    @State private var changed = false
    /// The tool that is on: crop, hide, or none.
    @State private var tool: String? = nil
    /// Whether the crop is a square.
    @State private var square = false
    /// How a hidden rectangle is hidden.
    @State private var hideMode: HideMode = .black
    /// The part that stays (crop).
    @State private var sel: EditRect?
    /// The rectangle being drawn (hide).
    @State private var draft: EditRect?
    /// Where the drag began, in picture pixels.
    @State private var dragStart: (x: Int, y: Int)?
    /// The selection the drag is moving.
    @State private var dragMove: EditRect?

    var body: some View {
        VStack(spacing: 0) {
            bar
            stage
            foot
        }
        .frame(width: 720, height: 560)
        .background(Color.black)
        .onAppear { open() }
    }

    // ---------- the bar ----------

    /// The bar: Cancel, Undo, Reset and Done (the web's own order).
    private var bar: some View {
        HStack(spacing: 8) {
            Button("Cancel") { onCancel() }
                .buttonStyle(.plain)
                .foregroundStyle(Cha7Palette.text)
            Spacer(minLength: 8)
            Button { undo() } label: {
                FaIcon("undo", size: 14)
                    .foregroundStyle(Cha7Palette.text)
            }
            .buttonStyle(.plain)
            .disabled(steps.isEmpty)
            .accessibilityLabel("Undo the last step")
            .help("Undo")
            Button("Reset") { reset() }
                .buttonStyle(.plain)
                .foregroundStyle(steps.isEmpty ? Cha7Palette.muted : Cha7Palette.text)
                .disabled(steps.isEmpty)
            Button(avatar ? "Use photo" : "Done") { done() }
                .buttonStyle(.plain)
                .font(Cha7Type.smallMedium)
                .foregroundStyle(ready ? Cha7Palette.accent : Cha7Palette.muted)
                .disabled(!ready)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Cha7Palette.panel)
    }

    // ---------- the stage ----------

    /// The picture, and the layer that is drawn on it.
    private var stage: some View {
        ZStack {
            Color.black
            if let view {
                GeometryReader { geo in
                    let s = min(1, max(0, geo.size.width - 16) / CGFloat(max(1, dims.w)),
                               max(0, geo.size.height - 8) / CGFloat(max(1, dims.h)))
                    let shown = CGSize(width: max(1, floor(CGFloat(dims.w) * s)),
                                      height: max(1, floor(CGFloat(dims.h) * s)))
                    ZStack {
                        Image(decorative: view, scale: 1, orientation: .up)
                            .resizable()
                            .frame(width: shown.width, height: shown.height)
                        overlay(size: shown)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if error == nil {
                Text("Opening…")
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
            }
        }
        .clipped()
    }

    /// The selection and the rectangle being drawn, over the picture.
    /// The size of the picture on screen, in points: the gesture's
    /// coordinates are in it, and the picture's are in pixels.
    @State private var shownSize: CGSize = .zero
    private func overlay(size: CGSize) -> some View {
        Canvas { context, canvasSize in
            let scale = canvasSize.width / CGFloat(max(1, dims.w))
            let line = max(2, round(CGFloat(max(dims.w, dims.h)) / 300))
            if tool == "crop", let sel {
                // Everything outside the selection is dimmed.
                var dim = Path(CGRect(origin: .zero, size: canvasSize))
                dim.addRect(CGRect(x: sel.x, y: sel.y, width: sel.w, height: sel.h))
                context.fill(dim, with: .color(.black.opacity(0.55)), style: FillStyle(eoFill: true))
                let r = CGRect(x: sel.x, y: sel.y, width: sel.w, height: sel.h)
                context.stroke(Path(r), with: .color(.white), lineWidth: line)
                if avatar {
                    // A profile photo is shown round: the circle is what is
                    // seen of the square.
                    let centre = CGPoint(x: r.midX, y: r.midY)
                    let radius = min(r.width, r.height) / 2
                    context.stroke(Path(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius,
                                                           width: radius * 2, height: radius * 2)),
                                   with: .color(.white.opacity(0.7)), lineWidth: line)
                }
            }
            if let draft {
                let r = CGRect(x: draft.x, y: draft.y, width: draft.w, height: draft.h)
                context.fill(Path(r), with: .color(.black.opacity(hideMode == .black ? 1 : 0.5)))
                context.stroke(Path(r), with: .color(.white), lineWidth: line)
            }
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .gesture(dragGesture)
        .onAppear { shownSize = size }
        .onChange(of: size.width) { _, w in shownSize = CGSize(width: w, height: size.height) }
    }

    /// The drag: a crop is drawn or moved, a hidden rectangle is drawn.
    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard tool != nil, ready, dragStart == nil else { return }
                let p = point(value.location, size: shownSize)
                if tool == "crop" {
                    if let sel, PhotoEdit.inRect(sel, x: p.x, y: p.y),
                       !(sel.w == dims.w && sel.h == dims.h) {
                        // Inside the selection: it moves.
                        dragStart = (p.x, p.y)
                        dragMove = sel
                    } else {
                        dragStart = (p.x, p.y)
                        dragMove = nil
                    }
                } else {
                    dragStart = (p.x, p.y)
                }
            }
            .onEnded { value in
                let p = point(value.location, size: shownSize)
                if tool == "hide" {
                    if let start = dragStart {
                        let r = PhotoEdit.dragRect(x0: start.x, y0: start.y, x1: p.x, y1: p.y,
                                                  width: dims.w, height: dims.h)
                        if r.w >= PhotoEdit.minHide && r.h >= PhotoEdit.minHide {
                            push(.hide(r, hideMode))
                        }
                    }
                } else if tool == "crop" {
                    if let move = dragMove, let start = dragStart {
                        sel = PhotoEdit.moveRect(move, dx: p.x - start.x, dy: p.y - start.y,
                                                width: dims.w, height: dims.h)
                    } else if let start = dragStart {
                        let r = PhotoEdit.dragRect(x0: start.x, y0: start.y, x1: p.x, y1: p.y,
                                                  width: dims.w, height: dims.h, square: square)
                        if r.w >= 2 && r.h >= 2 { sel = r }
                    }
                }
                dragStart = nil
                dragMove = nil
            }
    }

    /// A point of the picture, in picture pixels.
    ///
    /// The gesture's location is in the canvas' own coordinates, and the
    /// canvas is the picture's own size: the two are the same scale.
    private func point(_ location: CGPoint, size: CGSize) -> (x: Int, y: Int) {
        let scale = CGFloat(max(1, dims.w)) / max(1, size.width)
        let x = Int((location.x * scale).rounded())
        let y = Int((location.y * scale).rounded())
        return (max(0, min(dims.w, x)), max(0, min(dims.h, y)))
    }

    // ---------- the foot ----------

    /// The tools and the tip, at the bottom.
    private var foot: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error {
                Text(error)
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.danger)
            }
            if tool == "crop" && !avatar {
                HStack(spacing: 8) {
                    segment(["Free", "Square"], pressed: square ? 1 : 0) {
                        square = ($0 == 1)
                        sel = PhotoEdit.startCrop(width: dims.w, height: dims.h, square: square)
                    }
                    Button { applyCrop() } label: {
                        Label {
                            Text("Crop")
                        } icon: {
                            FaIcon("check", size: 13.6)
                        }
                            .font(Cha7Type.smallMedium)
                            .foregroundStyle(Cha7Palette.accent)
                    }
                    .buttonStyle(.plain)
                    .disabled(!canCrop)
                }
                Text("Drag over the part to keep. Drag inside the frame to move it.")
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
            } else if tool == "hide" {
                segment(["Black box", "Pixelate"], pressed: hideMode == .black ? 0 : 1) {
                    hideMode = ($0 == 0) ? .black : .pixel
                }
                Text(hideMode == .black
                     ? "Drag over what to hide: a face, a name, a number. A black box is the safest: nothing of what is under it is sent."
                     : "Drag over what to hide: a face, a name, a number. Pixelate uses big blocks. For anything that matters, use the black box: it keeps nothing.")
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
            } else if avatar {
                Text("Drag over the part to use, or drag inside the frame to move it. It is shown round, and small.")
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
            }
            HStack(spacing: 6) {
                if !avatar {
                    toolButton("Crop", icon: "crop", on: tool == "crop") { pick("crop") }
                }
                toolButton("Rotate", icon: "retry", on: false) { rotate() }
                if !avatar {
                    toolButton("Hide", icon: "eye-slash", on: tool == "hide") { pick("hide") }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Cha7Palette.panel)
    }

    /// A tool button, the web's `.tool`.
    private func toolButton(_ title: String, icon: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label {
                Text(title)
            } icon: {
                FaIcon(icon, size: 13.6)
            }
                .font(Cha7Type.smallMedium)
                .foregroundStyle(on ? Cha7Palette.accent : Cha7Palette.text)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 6)
                    .fill(Cha7Palette.panel2))
                .overlay(RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(on ? Cha7Palette.accent : Cha7Palette.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(!ready)
    }

    /// A segment of two choices, the web's `.seg`.
    private func segment(_ titles: [String], pressed: Int, onPick: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(titles.enumerated()), id: \.offset) { index, title in
                Button { onPick(index) } label: {
                    Text(title)
                        .font(Cha7Type.note)
                        .foregroundStyle(index == pressed ? Cha7Palette.accentInk : Cha7Palette.text)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(index == pressed ? Cha7Palette.accent : Cha7Palette.panel2)
                }
                .buttonStyle(.plain)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Cha7Palette.border, lineWidth: 1))
    }

    // ---------- the work ----------

    /// Opens the picture.
    private func open() {
        guard let image = PhotoDraw.image(bytes: source) else {
            error = "Can't read that image."
            return
        }
        base = image
        steps = initial
        changed = !initial.isEmpty
        tool = avatar ? "crop" : nil
        square = avatar
        redraw()
        ready = true
        if avatar { sel = PhotoEdit.startCrop(width: dims.w, height: dims.h, square: true) }
    }

    /// The picture with the steps on it, again.
    private func redraw() {
        guard let base else { return }
        let out = PhotoDraw.render(base, steps: steps)
        view = out
        dims = (out.width, out.height)
    }

    /// A step, on top of the ones there are.
    private func push(_ step: EditStep) {
        guard let base else { return }
        steps.append(step)
        changed = true
        redraw()
        if tool == "crop" { sel = PhotoEdit.startCrop(width: dims.w, height: dims.h, square: square) }
    }

    /// Undo: the last step goes, and the picture is drawn again.
    private func undo() {
        guard !steps.isEmpty else { return }
        steps.removeLast()
        changed = true
        redraw()
        if tool == "crop" { sel = PhotoEdit.startCrop(width: dims.w, height: dims.h, square: square) }
    }

    /// Reset: every step goes.
    private func reset() {
        changed = changed || !steps.isEmpty
        steps = []
        tool = avatar ? "crop" : nil
        sel = nil
        draft = nil
        redraw()
        if avatar { sel = PhotoEdit.startCrop(width: dims.w, height: dims.h, square: true) }
    }

    /// A quarter turn.
    private func rotate() {
        push(.rotate)
    }

    /// A tool on or off.
    private func pick(_ t: String) {
        tool = (tool == t) ? nil : t
        draft = nil
        sel = (tool == "crop") ? PhotoEdit.startCrop(width: dims.w, height: dims.h, square: square) : nil
    }

    /// The crop goes on.
    private func applyCrop() {
        guard let sel, PhotoEdit.canCrop(sel, width: dims.w, height: dims.h) else { return }
        push(.crop(sel))
        tool = nil
        self.sel = nil
    }

    /// Whether the selection can be cropped to.
    private var canCrop: Bool {
        PhotoEdit.canCrop(sel, width: dims.w, height: dims.h)
    }

    /// Done: the picture is encoded and handed back.
    private func done() {
        guard ready, let view else { return }
        if avatar {
            let chosen = (sel.map { PhotoEdit.canCrop($0, width: dims.w, height: dims.h) } ?? false)
                ? sel!
                : PhotoEdit.startCrop(width: dims.w, height: dims.h, square: true)
            guard let square = AvatarEncoder.cropSquare(view, rect: chosen),
                  let encoded = AvatarEncoder.encode(square) else {
                error = "Can't use that picture."
                return
            }
            if let onAvatar { onAvatar(encoded) } else { onCancel() }
            return
        }
        guard changed else {
            // Nothing was done: the picture stays as it is.
            onCancel()
            return
        }
        guard let data = PhotoDraw.encode(view, mime: "image/jpeg") else {
            error = "Can't encode that image."
            return
        }
        onDone(data, steps)
    }
}
