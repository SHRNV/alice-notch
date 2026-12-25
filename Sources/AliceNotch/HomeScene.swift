import AppKit
import Combine
import SceneKit
import simd
import Metal

/// 3D-модель квартиры: строится из HomePlan, живёт состоянием устройств из HomeStore.
@MainActor
final class HomeScene: ObservableObject {
    let scene = SCNScene()
    let cameraNode = SCNNode()
    let plan: HomePlan
    /// Показывается встроенная демо-квартира, а не план пользователя
    let isDemo: Bool

    /// Устройство под курсором (индекс в plan.devices)
    @Published private(set) var hovered: Int?
    /// Комната под курсором (когда курсор на полу, а не на устройстве)
    @Published private(set) var hoveredRoom: String?
    private var selectedRoomName: String?
    private static let hoverColor = NSColor(srgbRed: 0.36, green: 0.22, blue: 0.78, alpha: 1)
    /// Ракурс по умолчанию: спереди со стороны окон, чуть справа — видно и стену с бра, и кухню
    static let defaultYaw: Double = 0.14
    private var yaw: Double = HomeScene.defaultYaw
    /// Вид сверху (план)
    @Published private(set) var topView = false

    private weak var store: HomeStore?
    private let root = SCNNode()
    private var center = SIMD2<Double>(0, 0)
    private var extent = (x0: 0.0, z0: 0.0, x1: 1.0, z1: 1.0)
    private var roomBits: [String: Int] = [:]
    private var floorMaterials: [String: [SCNMaterial]] = [:]
    private var cutWalls: [(node: SCNNode, normal: SIMD2<Double>)] = []
    private var visuals: [Int: DeviceVisual] = [:]
    private var linked: [Int: String] = [:]
    private var powerLinked: [Int: String] = [:]
    private var aspect: CGFloat = 1
    private var cancellables = Set<AnyCancellable>()
    /// Снимок для виджета: камера без анимации и всегда в наклоне, а не сверху
    private var snapshotMode = false

    private var H: Double { plan.wallHeight }

    init?(store: HomeStore) {
        guard let plan = PlanStore.load() else { return nil }
        self.plan = plan
        self.isDemo = !PlanStore.hasCustomPlan
        self.store = store
        store.configureGroups(plan.groups ?? [])
        build()
        apply(store.devices)
        highlight(roomID: store.selectedRoomID)

        store.$devices
            .sink { [weak self] _ in Task { @MainActor in self?.refreshFromStore() } }
            .store(in: &cancellables)
        store.$selectedRoomID
            .sink { [weak self] id in Task { @MainActor in self?.highlight(roomID: id) } }
            .store(in: &cancellables)
    }

    private func refreshFromStore() {
        guard let store else { return }
        apply(store.devices)
    }

    // MARK: - Координаты

    private func p(_ x: Double, _ y: Double, _ z: Double) -> SCNVector3 {
        SCNVector3(CGFloat(x - center.x), CGFloat(y), CGFloat(z - center.y))
    }

    private static func yawFor(_ facing: String?) -> Double {
        switch facing {
        case "+x": return .pi / 2
        case "-x": return -.pi / 2
        case "-z": return .pi
        default: return 0
        }
    }

    private static func color(_ hex: String) -> NSColor {
        var s = hex
        if s.hasPrefix("#") { s.removeFirst() }
        let v = UInt32(s, radix: 16) ?? 0x888888
        return NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                       blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    private static func mat(_ hex: String) -> SCNMaterial {
        let m = SCNMaterial()
        m.diffuse.contents = color(hex)
        m.lightingModel = .lambert
        return m
    }

    /// Ящик в мировых координатах плана
    private func box(_ x0: Double, _ z0: Double, _ x1: Double, _ z1: Double, _ y0: Double, _ y1: Double,
                     _ m: SCNMaterial, chamfer: Double = 0) -> SCNNode {
        let g = SCNBox(width: CGFloat(abs(x1 - x0)), height: CGFloat(y1 - y0), length: CGFloat(abs(z1 - z0)),
                       chamferRadius: CGFloat(chamfer))
        g.materials = [m]
        let n = SCNNode(geometry: g)
        n.position = p((x0 + x1) / 2, (y0 + y1) / 2, (z0 + z1) / 2)
        return n
    }

    /// Ящик в локальной системе предмета (x — ширина, z — вперёд к «лицу», y — вверх)
    private static func lbox(_ x0: Double, _ x1: Double, _ y0: Double, _ y1: Double, _ z0: Double, _ z1: Double,
                             _ m: SCNMaterial, chamfer: Double = 0) -> SCNNode {
        let g = SCNBox(width: CGFloat(x1 - x0), height: CGFloat(y1 - y0), length: CGFloat(z1 - z0),
                       chamferRadius: CGFloat(min(chamfer, (y1 - y0) / 2, (x1 - x0) / 2, (z1 - z0) / 2)))
        g.materials = [m]
        let n = SCNNode(geometry: g)
        n.position = SCNVector3(CGFloat((x0 + x1) / 2), CGFloat((y0 + y1) / 2), CGFloat((z0 + z1) / 2))
        return n
    }

    private func tag(_ node: SCNNode, rooms: Set<String>) {
        var mask = 1
        for r in rooms { mask |= roomBits[r] ?? 0 }
        node.enumerateHierarchy { n, _ in n.categoryBitMask = mask }
    }

    private func room(at x: Double, _ z: Double) -> String? {
        for r in plan.rooms {
            for rect in r.rects where rect.count == 4 {
                if x >= rect[0] && x <= rect[2] && z >= rect[1] && z <= rect[3] { return r.name }
            }
        }
        return nil
    }

    private func rooms(near x0: Double, _ z0: Double, _ x1: Double, _ z1: Double, pad: Double = 0.3) -> Set<String> {
        var out = Set<String>()
        for r in plan.rooms {
            for rect in r.rects where rect.count == 4 {
                if min(x0, x1) - pad <= rect[2] && max(x0, x1) + pad >= rect[0]
                    && min(z0, z1) - pad <= rect[3] && max(z0, z1) + pad >= rect[1] { out.insert(r.name) }
            }
        }
        return out
    }

    // MARK: - Построение

    private func build() {
        scene.background.contents = NSColor.clear
        scene.rootNode.addChildNode(root)

        // Габариты по стенам
        var xs: [Double] = [], zs: [Double] = []
        for w in plan.walls where w.from.count == 2 && w.to.count == 2 {
            xs += [w.from[0], w.to[0]]; zs += [w.from[1], w.to[1]]
        }
        extent = (xs.min() ?? 0, zs.min() ?? 0, xs.max() ?? 1, zs.max() ?? 1)
        center = SIMD2((extent.x0 + extent.x1) / 2, (extent.z0 + extent.z1) / 2)
        for (i, r) in plan.rooms.enumerated() { roomBits[r.name] = 1 << (i + 1) }

        buildFloors()
        buildWalls()
        for f in plan.furniture { buildFurniture(f) }
        for (i, d) in plan.devices.enumerated() { buildDevice(d, index: i) }
        buildLighting()

        let camera = SCNCamera()
        camera.usesOrthographicProjection = true
        camera.zNear = 0.1
        camera.zFar = 200
        cameraNode.camera = camera
        scene.rootNode.addChildNode(cameraNode)
        updateCamera()
    }

    private func buildFloors() {
        let base = box(extent.x0 - 0.05, extent.z0 - 0.05, extent.x1 + 0.05, extent.z1 + 0.05, -0.18, -0.03, Self.mat("#1c1c22"))
        root.addChildNode(base)
        for r in plan.rooms {
            let m = Self.mat(r.floor == "tile" ? "#8e9096" : "#9a7457")
            floorMaterials[r.name, default: []].append(m)
            for rect in r.rects where rect.count == 4 {
                let n = box(rect[0], rect[1], rect[2], rect[3], -0.03, 0, m)
                tag(n, rooms: [r.name])
                root.addChildNode(n)
            }
        }
    }

    private func buildWalls() {
        let side = Self.mat("#d7d2cb")
        let top = Self.mat("#2a2a30")
        let glass = SCNMaterial()
        glass.lightingModel = .constant
        glass.diffuse.contents = NSColor(srgbRed: 0.22, green: 0.29, blue: 0.52, alpha: 1)
        glass.transparency = 0.85

        for w in plan.walls where w.from.count == 2 && w.to.count == 2 {
            let a = SIMD2(w.from[0], w.from[1]), b = SIMD2(w.to[0], w.to[1])
            let length = simd_length(b - a)
            guard length > 0.01 else { continue }
            let dir = (b - a) / length
            let theta = atan2(-dir.y, dir.x)
            let group = SCNNode()

            func segment(_ t0: Double, _ t1: Double, _ y0: Double, _ y1: Double, _ m: [SCNMaterial], thickness: Double) {
                guard t1 - t0 > 0.005, y1 - y0 > 0.005 else { return }
                let g = SCNBox(width: CGFloat(t1 - t0), height: CGFloat(y1 - y0), length: CGFloat(thickness), chamferRadius: 0)
                g.materials = m
                let n = SCNNode(geometry: g)
                let mid = a + dir * ((t0 + t1) / 2)
                n.position = p(mid.x, (y0 + y1) / 2, mid.y)
                n.eulerAngles.y = CGFloat(theta)
                group.addChildNode(n)
            }
            let solid = [side, side, side, side, top, side]

            // Проёмы на этой стене
            var cuts: [(t0: Double, t1: Double, o: HomePlan.Opening)] = []
            for o in plan.openings where o.from.count == 2 && o.to.count == 2 {
                let oa = SIMD2(o.from[0], o.from[1]), ob = SIMD2(o.to[0], o.to[1])
                let normal = SIMD2(-dir.y, dir.x)
                guard abs(simd_dot(oa - a, normal)) < w.thickness / 2 + 0.05,
                      abs(simd_dot(ob - a, normal)) < w.thickness / 2 + 0.05 else { continue }
                let t0 = simd_dot(oa - a, dir), t1 = simd_dot(ob - a, dir)
                cuts.append((min(t0, t1), max(t0, t1), o))
            }
            cuts.sort { $0.t0 < $1.t0 }

            var cursor = 0.0
            for c in cuts {
                segment(cursor, c.t0, 0, H, solid, thickness: w.thickness)
                let head = c.o.head ?? 2.1
                segment(c.t0, c.t1, head, H, solid, thickness: w.thickness)
                switch c.o.type {
                case "window":
                    let sill = c.o.sill ?? 0.85
                    segment(c.t0, c.t1, 0, sill, solid, thickness: w.thickness)
                    segment(c.t0, c.t1, sill, head, [glass], thickness: 0.03)
                case "balcony":
                    segment(c.t0, c.t1, 0, head, [glass], thickness: 0.03)
                default:
                    break
                }
                cursor = max(cursor, c.t1)
            }
            segment(cursor, length, 0, H, solid, thickness: w.thickness)

            let mid = (a + b) / 2
            tag(group, rooms: rooms(near: a.x, a.y, b.x, b.y))
            root.addChildNode(group)

            if w.exterior == true {
                var n = SIMD2(-dir.y, dir.x)
                if simd_dot(mid - center, n) < 0 { n = -n }
                cutWalls.append((group, n))
            }
        }
    }

    // MARK: - Мебель

    private func buildFurniture(_ f: HomePlan.Furniture) {
        guard f.rect.count == 4 else { return }
        let x0 = min(f.rect[0], f.rect[2]), x1 = max(f.rect[0], f.rect[2])
        let z0 = min(f.rect[1], f.rect[3]), z1 = max(f.rect[1], f.rect[3])
        let alongX = f.facing == "+x" || f.facing == "-x"
        let w = alongX ? z1 - z0 : x1 - x0      // ширина (поперёк «лица»)
        let d = alongX ? x1 - x0 : z1 - z0      // глубина (вдоль «лица»)
        let h = f.height
        let node = SCNNode()
        node.position = p((x0 + x1) / 2, f.elevation ?? 0, (z0 + z1) / 2)
        node.eulerAngles.y = CGFloat(Self.yawFor(f.facing))
        let hw = w / 2, hd = d / 2
        let tint = f.color.map(Self.mat)

        switch f.type {
        case "wardrobe", "cabinet":
            let body = Self.mat("#e6e1d8"), seam = Self.mat("#b9b2a7")
            let hh = h ?? 2.3
            node.addChildNode(Self.lbox(-hw, hw, 0, hh, -hd, hd, tint ?? body, chamfer: 0.01))
            let doors = max(1, Int((w / 0.5).rounded()))
            for i in 1..<doors {
                let x = -hw + Double(i) * w / Double(doors)
                node.addChildNode(Self.lbox(x - 0.005, x + 0.005, 0.05, hh - 0.05, hd, hd + 0.004, seam))
            }
        case "bench":
            node.addChildNode(Self.lbox(-hw, hw, 0, (h ?? 0.45) - 0.05, -hd, hd, Self.mat("#ece9e4")))
            node.addChildNode(Self.lbox(-hw, hw, (h ?? 0.45) - 0.05, h ?? 0.45, -hd, hd, Self.mat("#4a4b50"), chamfer: 0.02))
        case "slats":
            let wood = Self.mat("#b06a3e")
            let count = max(3, Int(w / 0.12))
            for i in 0..<count {
                let x = -hw + (Double(i) + 0.5) * w / Double(count)
                node.addChildNode(Self.lbox(x - 0.03, x + 0.03, 0, h ?? 1.7, -hd, hd, wood))
                if i % 2 == 0 { node.addChildNode(Self.lbox(x - 0.015, x + 0.015, (h ?? 1.7) * 0.7, (h ?? 1.7) * 0.7 + 0.04, hd, hd + 0.06, wood)) }
            }
        case "bath":
            let white = Self.mat("#f2f2f0"), inner = Self.mat("#c9d3da")
            let hh = h ?? 0.55
            node.addChildNode(Self.lbox(-hw, hw, 0, hh, -hd, hd, white, chamfer: 0.04))
            node.addChildNode(Self.lbox(-hw + 0.07, hw - 0.07, hh - 0.02, hh + 0.002, -hd + 0.07, hd - 0.07, inner, chamfer: 0.08))
        case "toilet":
            let white = Self.mat("#f4f4f2")
            node.addChildNode(Self.lbox(-hw, hw, 0.35, 0.95, -hd, -hd + 0.15, Self.mat("#3a3b40")))
            let bowl = SCNNode(geometry: SCNCylinder(radius: CGFloat(min(hw, 0.19)), height: 0.4))
            bowl.geometry?.materials = [white]
            bowl.position = SCNVector3(0, 0.2, CGFloat(-hd + 0.15 + 0.2))
            bowl.scale = SCNVector3(1, 1, 1.3)
            node.addChildNode(bowl)
        case "washbasin":
            let hh = h ?? 0.85
            node.addChildNode(Self.lbox(-hw, hw, 0.3, hh - 0.08, -hd, hd - 0.05, Self.mat("#d9d4cc")))
            node.addChildNode(Self.lbox(-hw, hw, hh - 0.08, hh, -hd, hd, Self.mat("#f4f4f2"), chamfer: 0.03))
        case "kitchen":
            let hh = h ?? 0.9
            node.addChildNode(Self.lbox(-hw, hw, 0.1, hh - 0.04, -hd, hd - 0.03, Self.mat("#3b3d43")))
            node.addChildNode(Self.lbox(-hw, hw, hh - 0.04, hh, -hd, hd, Self.mat("#8c8e93")))
            // Мойка и варочная панель
            let sink = SCNNode(geometry: SCNCylinder(radius: 0.21, height: 0.02))
            sink.geometry?.materials = [Self.mat("#c8ccd0")]
            sink.position = SCNVector3(CGFloat(hw - 0.3), CGFloat(hh + 0.005), 0)
            node.addChildNode(sink)
            node.addChildNode(Self.lbox(-0.05, 0.55, hh, hh + 0.01, -0.25, 0.25, Self.mat("#111114")))
        case "upper":
            node.addChildNode(Self.lbox(-hw, hw, 0, h ?? 0.75, -hd, hd, Self.mat("#3b3d43")))
        case "fridge":
            let hh = h ?? 2.2
            node.addChildNode(Self.lbox(-hw, hw, 0, hh, -hd, hd, Self.mat("#a9adb2"), chamfer: 0.01))
            node.addChildNode(Self.lbox(-hw + 0.03, hw - 0.03, 1.55, 1.57, hd, hd + 0.005, Self.mat("#6f7277")))
            node.addChildNode(Self.lbox(-hw + 0.08, hw - 0.08, 1.7, 1.95, hd, hd + 0.01, Self.mat("#202124")))
        case "table":
            let hh = h ?? 0.75, m = tint ?? Self.mat("#6b6d72"), leg = Self.mat("#2b2c30")
            node.addChildNode(Self.lbox(-hw, hw, hh - 0.04, hh, -hd, hd, m))
            for sx in [-1.0, 1.0] { for sz in [-1.0, 1.0] {
                node.addChildNode(Self.lbox(sx * (hw - 0.05) - 0.02, sx * (hw - 0.05) + 0.02, 0, hh - 0.04, sz * (hd - 0.05) - 0.02, sz * (hd - 0.05) + 0.02, leg))
            } }
        case "chair":
            let m = tint ?? Self.mat("#4c4e55")
            node.addChildNode(Self.lbox(-hw, hw, 0.42, 0.48, -hd, hd, m, chamfer: 0.03))
            node.addChildNode(Self.lbox(-hw, hw, 0.48, 0.85, -hd, -hd + 0.06, m, chamfer: 0.03))
            node.addChildNode(Self.lbox(-0.02, 0.02, 0, 0.42, -0.02, 0.02, Self.mat("#202124")))
        case "officeChair":
            let m = Self.mat("#cfcfd2")
            node.addChildNode(Self.lbox(-hw + 0.05, hw - 0.05, 0.42, 0.5, -hd + 0.05, hd - 0.05, m, chamfer: 0.04))
            node.addChildNode(Self.lbox(-hw + 0.05, hw - 0.05, 0.5, 0.95, -hd + 0.03, -hd + 0.1, m, chamfer: 0.04))
            node.addChildNode(Self.lbox(-0.03, 0.03, 0, 0.42, -0.03, 0.03, Self.mat("#c6a37a")))
        case "rug":
            node.addChildNode(Self.lbox(-hw, hw, 0, 0.012, -hd, hd, tint ?? Self.mat("#5d5753")))
        case "sofa":
            let fabric = Self.mat("#6e6c6a"), cushion = Self.mat("#7f7d7a")
            node.addChildNode(Self.lbox(-hw, hw, 0.08, 0.38, -hd, hd, fabric, chamfer: 0.04))
            node.addChildNode(Self.lbox(-hw + 0.2, hw - 0.2, 0.38, 0.46, -hd + 0.22, hd - 0.02, cushion, chamfer: 0.04))
            node.addChildNode(Self.lbox(-hw, hw, 0.08, 0.82, -hd, -hd + 0.22, fabric, chamfer: 0.06))
            node.addChildNode(Self.lbox(-hw, -hw + 0.2, 0.08, 0.6, -hd, hd, fabric, chamfer: 0.05))
            node.addChildNode(Self.lbox(hw - 0.2, hw, 0.08, 0.6, -hd, hd, fabric, chamfer: 0.05))
        case "chaise":
            // Оттоманка углового дивана: продолжение сиденья, без спинки и подлокотника
            let fabric = Self.mat("#6e6c6a"), cushion = Self.mat("#7f7d7a")
            node.addChildNode(Self.lbox(-hw, hw, 0.08, 0.38, -hd - 0.02, hd, fabric, chamfer: 0.03))
            node.addChildNode(Self.lbox(-hw + 0.02, hw - 0.02, 0.38, 0.46, -hd, hd - 0.02, cushion, chamfer: 0.04))
        case "coffee":
            let g = SCNCylinder(radius: CGFloat(min(hw, hd)), height: CGFloat(h ?? 0.4))
            g.radialSegmentCount = 3
            g.materials = [Self.mat("#a36a3c")]
            let n = SCNNode(geometry: g)
            n.position = SCNVector3(0, CGFloat((h ?? 0.4) / 2), 0)
            node.addChildNode(n)
        case "sideboard":
            // Белые ящики с деревянной столешницей (как у стола рядом)
            let hh = h ?? 0.75, white = Self.mat("#eceae6"), seam = Self.mat("#c4c0b8")
            node.addChildNode(Self.lbox(-hw, hw, 0.05, hh - 0.04, -hd, hd - 0.01, white))
            node.addChildNode(Self.lbox(-hw, hw, hh - 0.04, hh, -hd, hd, Self.mat("#9a6236")))
            let n = max(2, Int(w / 0.4))
            for i in 1..<n {
                let x = -hw + Double(i) * w / Double(n)
                node.addChildNode(Self.lbox(x - 0.004, x + 0.004, 0.08, hh - 0.03, hd, hd + 0.004, seam))
            }
        case "tv":
            let hh = h ?? 0.8
            node.addChildNode(Self.lbox(-hw, hw, 0, hh, -hd, hd, Self.mat("#0d0d10"), chamfer: 0.005))
        case "desk":
            let hh = h ?? 0.75, wood = Self.mat("#9a6236")
            node.addChildNode(Self.lbox(-hw, hw, hh - 0.04, hh, -hd, hd, wood))
            node.addChildNode(Self.lbox(-hw, -hw + 0.04, 0, hh - 0.04, -hd, hd, wood))
        case "shelf":
            let wood = Self.mat("#55575d")
            let hh = h ?? 0.8
            for i in 0..<3 {
                let y = Double(i) * hh / 2
                node.addChildNode(Self.lbox(-hw, hw, y, y + 0.03, -hd, hd, wood))
            }
        case "imac":
            let hh = h ?? 0.45
            let screen = SCNMaterial()
            screen.diffuse.contents = NSColor(srgbRed: 0.42, green: 0.24, blue: 0.62, alpha: 1)
            screen.emission.contents = NSColor(srgbRed: 0.25, green: 0.12, blue: 0.38, alpha: 1)
            node.addChildNode(Self.lbox(-hw, hw, 0.12, hh, -0.02, 0.02, Self.mat("#d6d6d8")))
            node.addChildNode(Self.lbox(-hw + 0.02, hw - 0.02, 0.17, hh - 0.02, 0.02, 0.025, screen))
            node.addChildNode(Self.lbox(-0.05, 0.05, 0, 0.14, -0.06, -0.02, Self.mat("#bdbdc0")))
        case "bed":
            let frame = Self.mat("#5e5f66"), linen = Self.mat("#f1efea"), blanket = Self.mat("#8c95a8")
            node.addChildNode(Self.lbox(-hw, hw, 0.05, 0.32, -hd, hd, frame, chamfer: 0.03))
            node.addChildNode(Self.lbox(-hw + 0.04, hw - 0.04, 0.32, 0.52, -hd + 0.1, hd - 0.04, linen, chamfer: 0.05))
            node.addChildNode(Self.lbox(-hw, hw, 0.05, 1.05, -hd, -hd + 0.08, frame, chamfer: 0.03))
            node.addChildNode(Self.lbox(-hw + 0.08, -0.04, 0.52, 0.64, -hd + 0.14, -hd + 0.5, linen, chamfer: 0.05))
            node.addChildNode(Self.lbox(0.04, hw - 0.08, 0.52, 0.64, -hd + 0.14, -hd + 0.5, linen, chamfer: 0.05))
            node.addChildNode(Self.lbox(-hw + 0.03, hw - 0.03, 0.5, 0.56, -hd + 0.65, hd - 0.02, blanket, chamfer: 0.03))
        case "curtain":
            node.addChildNode(Self.lbox(-hw, hw, 0.02, h ?? 2.5, -hd, hd, Self.mat("#3c3e45")))
        case "plant":
            let pot = SCNNode(geometry: SCNCylinder(radius: CGFloat(min(hw, hd) * 0.7), height: 0.3))
            pot.geometry?.materials = [Self.mat("#3f4a72")]
            pot.position = SCNVector3(0, 0.15, 0)
            node.addChildNode(pot)
            for (i, r) in [0.22, 0.18, 0.14].enumerated() {
                let leaf = SCNNode(geometry: SCNSphere(radius: CGFloat(r)))
                leaf.geometry?.materials = [Self.mat("#1f4a3a")]
                leaf.position = SCNVector3(0, CGFloat(0.5 + Double(i) * 0.25), 0)
                node.addChildNode(leaf)
            }
        default:
            node.addChildNode(Self.lbox(-hw, hw, 0, h ?? 0.5, -hd, hd, tint ?? Self.mat("#8a8a90")))
        }

        let cx = (x0 + x1) / 2, cz = (z0 + z1) / 2
        tag(node, rooms: Set(room(at: cx, cz).map { [$0] } ?? []))
        root.addChildNode(node)
    }

    // MARK: - Устройства

    final class DeviceVisual {
        let node: SCNNode
        let kind: String
        var glow: [SCNMaterial] = []
        var lights: [(light: SCNLight, base: CGFloat)] = []
        var curtains: [(node: SCNNode, full: Double)] = []
        var curtainEnds: (SCNVector3, SCNVector3)?
        /// Пока штору тянут мышкой — её положение (0 закрыта … 1 открыта)
        var dragFraction: Double?
        var fan: SCNNode?
        var mist: SCNParticleSystem?

        init(node: SCNNode, kind: String) {
            self.node = node
            self.kind = kind
        }
    }

    private static func glowMaterial() -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = NSColor(white: 0.32, alpha: 1)
        return m
    }

    private func omni(_ intensity: CGFloat, end: CGFloat, room: String) -> SCNLight {
        let l = SCNLight()
        l.type = .omni
        l.intensity = 0
        l.attenuationStartDistance = 0.15
        l.attenuationEndDistance = end
        l.attenuationFalloffExponent = 1.6
        l.categoryBitMask = roomBits[room] ?? 1
        return l
    }

    /// Невидимая сфера, чтобы по маленькой лампе было легко попасть мышкой
    private static func hitArea(_ radius: Double) -> SCNNode {
        let m = SCNMaterial()
        m.colorBufferWriteMask = []
        m.writesToDepthBuffer = false
        let g = SCNSphere(radius: CGFloat(radius))
        g.materials = [m]
        return SCNNode(geometry: g)
    }

    private func buildDevice(_ d: HomePlan.Device, index: Int) {
        guard d.pos.count == 2 else { return }
        let node = SCNNode()
        node.name = "device:\(index)"
        let v = DeviceVisual(node: node, kind: d.kind)

        switch d.kind {
        case "spots", "ceiling":
            let points = d.points ?? [d.pos]
            for (i, pt) in points.enumerated() where pt.count == 2 {
                let g = Self.glowMaterial()
                v.glow.append(g)
                let rim = SCNNode(geometry: SCNCylinder(radius: 0.075, height: 0.025))
                rim.geometry?.materials = [Self.mat("#1d1d22")]
                rim.position = p(pt[0], H - 0.03, pt[1])
                node.addChildNode(rim)
                let disc = SCNNode(geometry: SCNCylinder(radius: 0.055, height: 0.03))
                disc.geometry?.materials = [g]
                disc.position = p(pt[0], H - 0.045, pt[1])
                node.addChildNode(disc)
                let hit = Self.hitArea(0.22)
                hit.position = p(pt[0], H - 0.05, pt[1])
                node.addChildNode(hit)
                // Один источник света на пару светильников — не упираемся в лимит SceneKit
                if i % 2 == 0 {
                    let next = i + 1 < points.count ? points[i + 1] : pt
                    let l = omni(0, end: 3.2, room: d.room)
                    let ln = SCNNode()
                    ln.light = l
                    ln.position = p((pt[0] + next[0]) / 2, H - 0.45, (pt[1] + next[1]) / 2)
                    node.addChildNode(ln)
                    v.lights.append((l, 780))
                }
            }

        case "pendant":
            let cord = SCNNode(geometry: SCNCylinder(radius: 0.006, height: CGFloat(H - 1.95)))
            cord.geometry?.materials = [Self.mat("#111111")]
            cord.position = p(d.pos[0], (H + 1.95) / 2, d.pos[1])
            node.addChildNode(cord)
            let shade = SCNNode(geometry: SCNCone(topRadius: 0.05, bottomRadius: 0.2, height: 0.2))
            shade.geometry?.materials = [Self.mat("#e8e2d6")]
            shade.position = p(d.pos[0], 1.85, d.pos[1])
            node.addChildNode(shade)
            let g = Self.glowMaterial()
            v.glow.append(g)
            let bulb = SCNNode(geometry: SCNSphere(radius: 0.06))
            bulb.geometry?.materials = [g]
            bulb.position = p(d.pos[0], 1.76, d.pos[1])
            node.addChildNode(bulb)
            let l = omni(0, end: 3.0, room: d.room)
            let ln = SCNNode(); ln.light = l; ln.position = p(d.pos[0], 1.6, d.pos[1])
            node.addChildNode(ln)
            v.lights.append((l, 800))

        case "sconce":
            let y = d.height ?? 1.6
            let points = (d.points ?? [d.pos]).filter { $0.count == 2 }
            let g = Self.glowMaterial()
            v.glow.append(g)
            for pt in points {
                let holder = SCNNode()
                holder.position = p(pt[0], y, pt[1])
                holder.eulerAngles.y = CGFloat(Self.yawFor(d.facing))
                holder.addChildNode(Self.lbox(-0.07, 0.07, -0.1, 0.1, 0, 0.06, Self.mat("#2b2b30"), chamfer: 0.01))
                holder.addChildNode(Self.lbox(-0.055, 0.055, -0.08, 0.08, 0.06, 0.1, g, chamfer: 0.02))
                let hit = Self.hitArea(0.2); hit.position = SCNVector3(0, 0, 0.08)
                holder.addChildNode(hit)
                node.addChildNode(holder)
            }
            if !points.isEmpty {
                let cx = points.map { $0[0] }.reduce(0, +) / Double(points.count)
                let cz = points.map { $0[1] }.reduce(0, +) / Double(points.count)
                let holder = SCNNode()
                holder.position = p(cx, y, cz)
                holder.eulerAngles.y = CGFloat(Self.yawFor(d.facing))
                let l = omni(0, end: points.count > 1 ? 3.0 : 2.4, room: d.room)
                let ln = SCNNode(); ln.light = l; ln.position = SCNVector3(0, 0.1, 0.45)
                holder.addChildNode(ln)
                node.addChildNode(holder)
                v.lights.append((l, points.count > 1 ? 700 : 520))
            }

        case "strip":
            let y = d.height ?? (H - 0.1)
            let paths = d.paths ?? [[d.pos, d.to ?? d.pos]]
            let g = Self.glowMaterial()
            v.glow.append(g)
            var lightSpots: [SIMD2<Double>] = []
            for path in paths {
                for k in 0..<max(0, path.count - 1) where path[k].count == 2 && path[k + 1].count == 2 {
                    let a = SIMD2(path[k][0], path[k][1]), b = SIMD2(path[k + 1][0], path[k + 1][1])
                    let len = simd_length(b - a)
                    guard len > 0.01 else { continue }
                    let dir = (b - a) / len
                    let seg = SCNNode(geometry: SCNBox(width: CGFloat(len), height: 0.025, length: 0.035, chamferRadius: 0.005))
                    seg.geometry?.materials = [g]
                    let mid = (a + b) / 2
                    seg.position = p(mid.x, y, mid.y)
                    seg.eulerAngles.y = CGFloat(atan2(-dir.y, dir.x))
                    node.addChildNode(seg)
                    let hit = SCNNode(geometry: SCNBox(width: CGFloat(len), height: 0.25, length: 0.25, chamferRadius: 0))
                    let hm = SCNMaterial(); hm.colorBufferWriteMask = []; hm.writesToDepthBuffer = false
                    hit.geometry?.materials = [hm]
                    hit.position = seg.position
                    hit.eulerAngles = seg.eulerAngles
                    node.addChildNode(hit)
                    lightSpots.append(mid)
                }
            }
            // Свет чуть отступает от стены внутрь комнаты
            let roomCenter = roomCenterPoint(d.room)
            for s in Self.spread(lightSpots, max: 2) {
                let inward = simd_length(roomCenter - s) > 0.01 ? simd_normalize(roomCenter - s) * 0.45 : SIMD2(0, 0)
                let l = omni(0, end: 2.6, room: d.room)
                let ln = SCNNode(); ln.light = l
                ln.position = p(s.x + inward.x, y - 0.15, s.y + inward.y)
                node.addChildNode(ln)
                v.lights.append((l, 520))
            }

        case "track":
            let paths = d.paths ?? [[d.pos, d.to ?? d.pos]]
            let bar = Self.mat("#18181c")
            for path in paths where path.count >= 2 && path[0].count == 2 && path[path.count - 1].count == 2 {
                let a = SIMD2(path[0][0], path[0][1]), b = SIMD2(path[path.count - 1][0], path[path.count - 1][1])
                let len = simd_length(b - a)
                guard len > 0.01 else { continue }
                let dir = (b - a) / len
                let rail = SCNNode(geometry: SCNBox(width: CGFloat(len), height: 0.035, length: 0.045, chamferRadius: 0.005))
                rail.geometry?.materials = [bar]
                let mid = (a + b) / 2
                rail.position = p(mid.x, H - 0.03, mid.y)
                rail.eulerAngles.y = CGFloat(atan2(-dir.y, dir.x))
                node.addChildNode(rail)
                let heads = max(2, Int(len / 0.7))
                for i in 0..<heads {
                    let t = (Double(i) + 0.5) / Double(heads)
                    let pt = a + (b - a) * t
                    let head = SCNNode(geometry: SCNCylinder(radius: 0.035, height: 0.11))
                    head.geometry?.materials = [bar]
                    head.position = p(pt.x, H - 0.11, pt.y)
                    node.addChildNode(head)
                    let g = Self.glowMaterial()
                    v.glow.append(g)
                    let lens = SCNNode(geometry: SCNCylinder(radius: 0.026, height: 0.01))
                    lens.geometry?.materials = [g]
                    lens.position = p(pt.x, H - 0.17, pt.y)
                    node.addChildNode(lens)
                }
                let hit = SCNNode(geometry: SCNBox(width: CGFloat(len), height: 0.3, length: 0.3, chamferRadius: 0))
                let hm = SCNMaterial(); hm.colorBufferWriteMask = []; hm.writesToDepthBuffer = false
                hit.geometry?.materials = [hm]
                hit.position = rail.position
                hit.eulerAngles = rail.eulerAngles
                node.addChildNode(hit)
                let l = omni(0, end: 3.3, room: d.room)
                let ln = SCNNode(); ln.light = l; ln.position = p(mid.x, H - 0.6, mid.y)
                node.addChildNode(ln)
                v.lights.append((l, 700))
            }

        case "mirror":
            let y = d.height ?? 1.25
            let radius = d.radius ?? 0.55
            let holder = SCNNode()
            holder.position = p(d.pos[0], y, d.pos[1])
            holder.eulerAngles.y = CGFloat(Self.yawFor(d.facing))
            let glassM = SCNMaterial()
            glassM.lightingModel = .blinn
            glassM.diffuse.contents = NSColor(srgbRed: 0.72, green: 0.76, blue: 0.8, alpha: 1)
            glassM.specular.contents = NSColor.white
            let g = Self.glowMaterial()
            v.glow.append(g)
            if let half = d.half {
                // Полукруг: прямой край в точке pos, дуга — в сторону half
                let (a0, a1): (CGFloat, CGFloat) = half == "right" ? (-90, 90) : half == "up" ? (0, 180) : (90, 270)
                func halfDisc(_ r: Double) -> NSBezierPath {
                    let path = NSBezierPath()
                    path.move(to: .zero)
                    path.appendArc(withCenter: .zero, radius: CGFloat(r), startAngle: a0, endAngle: a1, clockwise: false)
                    path.close()
                    // Размеры в метрах: без мелкого шага SceneKit превращает дугу в треугольник
                    path.flatness = 0.002
                    return path
                }
                let disc = SCNNode(geometry: SCNShape(path: halfDisc(radius), extrusionDepth: 0.02))
                disc.geometry?.materials = [glassM]
                disc.position = SCNVector3(0, 0, 0.02)
                holder.addChildNode(disc)
                let band = halfDisc(radius + 0.012)
                band.append(halfDisc(radius - 0.012))
                band.windingRule = .evenOdd
                band.flatness = 0.002
                let ringShape = SCNShape(path: band, extrusionDepth: 0.025)
                ringShape.materials = [g]
                let ring = SCNNode(geometry: ringShape)
                ring.position = SCNVector3(0, 0, 0.025)
                holder.addChildNode(ring)
                let hit = Self.hitArea(Double(radius) * 0.7)
                let shift = radius * 0.45
                hit.position = half == "right" ? SCNVector3(CGFloat(shift), 0, 0.05)
                    : half == "up" ? SCNVector3(0, CGFloat(shift), 0.05) : SCNVector3(CGFloat(-shift), 0, 0.05)
                holder.addChildNode(hit)
            } else {
                let disc = SCNNode(geometry: SCNCylinder(radius: CGFloat(radius), height: 0.02))
                disc.geometry?.materials = [glassM]
                disc.eulerAngles.x = .pi / 2
                disc.position = SCNVector3(0, 0, 0.02)
                holder.addChildNode(disc)
                let ring = SCNNode(geometry: SCNTorus(ringRadius: CGFloat(radius), pipeRadius: 0.016))
                ring.geometry?.materials = [g]
                ring.eulerAngles.x = .pi / 2
                ring.position = SCNVector3(0, 0, 0.03)
                holder.addChildNode(ring)
            }
            let l = omni(0, end: 1.8, room: d.room)
            let ln = SCNNode(); ln.light = l
            ln.position = SCNVector3(CGFloat(d.half == "left" ? -radius * 0.4 : d.half == "right" ? radius * 0.4 : 0), 0, 0.4)
            holder.addChildNode(ln)
            v.lights.append((l, 320))
            node.addChildNode(holder)

        case "humidifier":
            // height — на какой высоте стоит (например, на тумбе)
            let base = d.height ?? 0
            let body = SCNNode(geometry: SCNCylinder(radius: 0.11, height: 0.3))
            body.geometry?.materials = [Self.mat("#17171b")]
            body.position = p(d.pos[0], base + 0.15, d.pos[1])
            node.addChildNode(body)
            let cap = SCNNode(geometry: SCNCylinder(radius: 0.09, height: 0.02))
            cap.geometry?.materials = [Self.mat("#2a2a30")]
            cap.position = p(d.pos[0], base + 0.31, d.pos[1])
            node.addChildNode(cap)
            let g = Self.glowMaterial()
            v.glow.append(g)
            let ring = SCNNode(geometry: SCNTorus(ringRadius: 0.085, pipeRadius: 0.01))
            ring.geometry?.materials = [g]
            ring.position = p(d.pos[0], base + 0.3, d.pos[1])
            node.addChildNode(ring)
            let mist = SCNParticleSystem()
            mist.birthRate = 0
            mist.particleLifeSpan = 1.6
            mist.particleLifeSpanVariation = 0.4
            mist.particleSize = 0.05
            mist.particleSizeVariation = 0.03
            mist.particleVelocity = 0.22
            mist.particleVelocityVariation = 0.08
            mist.spreadingAngle = 18
            mist.emittingDirection = SCNVector3(0, 1, 0)
            mist.particleColor = NSColor(white: 1, alpha: 0.35)
            mist.blendMode = .alpha
            mist.isAffectedByGravity = false
            mist.propertyControllers = [
                .opacity: SCNParticlePropertyController(animation: {
                    let a = CAKeyframeAnimation()
                    a.values = [0.0, 0.45, 0.0]
                    a.keyTimes = [0, 0.25, 1]
                    return a
                }())
            ]
            let emitter = SCNNode()
            emitter.position = p(d.pos[0], base + 0.33, d.pos[1])
            emitter.addParticleSystem(mist)
            node.addChildNode(emitter)
            v.mist = mist
            let hit = Self.hitArea(0.22); hit.position = p(d.pos[0], base + 0.15, d.pos[1])
            node.addChildNode(hit)

        case "curtains":
            let to = d.to ?? d.pos
            let a = SIMD2(d.pos[0], d.pos[1]), b = SIMD2(to[0], to[1])
            let len = simd_length(b - a)
            guard len > 0.1 else { break }
            let dir = (b - a) / len
            let theta = CGFloat(atan2(-dir.y, dir.x))
            let fabric = Self.mat("#4a4d56")
            let rail = SCNNode(geometry: SCNBox(width: CGFloat(len), height: 0.03, length: 0.05, chamferRadius: 0))
            rail.geometry?.materials = [Self.mat("#1d1d22")]
            let mid = (a + b) / 2
            rail.position = p(mid.x, 2.42, mid.y)
            rail.eulerAngles.y = theta
            node.addChildNode(rail)
            let half = len / 2
            v.curtainEnds = (p(a.x, 1.2, a.y), p(b.x, 1.2, b.y))
            for (anchor, sign) in [(a, 1.0), (b, -1.0)] {
                let holder = SCNNode()
                holder.position = p(anchor.x, 0, anchor.y)
                holder.eulerAngles.y = theta
                let panel = SCNNode()
                let cloth = SCNNode(geometry: SCNBox(width: CGFloat(half), height: 2.35, length: 0.06, chamferRadius: 0.02))
                cloth.geometry?.materials = [fabric]
                cloth.position = SCNVector3(CGFloat(sign * half / 2), 1.22, 0)
                panel.addChildNode(cloth)
                holder.addChildNode(panel)
                node.addChildNode(holder)
                v.curtains.append((panel, half))
            }

        case "fan":
            let y = d.height ?? 2.2
            let holder = SCNNode()
            holder.position = p(d.pos[0], y, d.pos[1])
            if d.facing == "down" {
                // На потолке: решётка смотрит вниз
                holder.eulerAngles.x = .pi / 2
            } else {
                holder.eulerAngles.y = CGFloat(Self.yawFor(d.facing))
            }
            holder.addChildNode(Self.lbox(-0.13, 0.13, -0.13, 0.13, 0, 0.03, Self.mat("#e9e9e9"), chamfer: 0.01))
            let blades = SCNNode()
            blades.position = SCNVector3(0, 0, 0.035)
            for i in 0..<3 {
                let blade = Self.lbox(-0.015, 0.015, 0, 0.09, -0.005, 0.005, Self.mat("#8e9096"))
                let pivot = SCNNode()
                pivot.eulerAngles.z = CGFloat(Double(i) * 2 * .pi / 3)
                pivot.addChildNode(blade)
                blades.addChildNode(pivot)
            }
            holder.addChildNode(blades)
            let hit = Self.hitArea(0.22); hit.position = SCNVector3(0, 0, 0.05)
            holder.addChildNode(hit)
            node.addChildNode(holder)
            v.fan = blades

        default:
            let hit = Self.hitArea(0.15)
            hit.position = p(d.pos[0], d.height ?? 1, d.pos[1])
            node.addChildNode(hit)
        }

        tag(node, rooms: [d.room])
        // Свет должен попадать на свою комнату, а не только на собственную лампу
        for (l, _) in v.lights { l.categoryBitMask = roomBits[d.room] ?? 1 }
        root.addChildNode(node)
        visuals[index] = v
    }

    /// Равномерно выбрать не больше max точек (лимит света на объект в SceneKit — 8)
    private static func spread(_ points: [SIMD2<Double>], max count: Int) -> [SIMD2<Double>] {
        guard points.count > count, count > 1 else { return Array(points.prefix(count)) }
        return (0..<count).map { points[Int((Double($0) * Double(points.count - 1) / Double(count - 1)).rounded())] }
    }

    private func roomCenterPoint(_ name: String) -> SIMD2<Double> {
        guard let r = plan.rooms.first(where: { $0.name == name }) else { return center }
        var sx = 0.0, sz = 0.0, area = 0.0
        for rect in r.rects where rect.count == 4 {
            let a = (rect[2] - rect[0]) * (rect[3] - rect[1])
            sx += (rect[0] + rect[2]) / 2 * a; sz += (rect[1] + rect[3]) / 2 * a; area += a
        }
        return area > 0 ? SIMD2(sx / area, sz / area) : center
    }

    private func buildLighting() {
        let ambient = SCNLight()
        ambient.type = .ambient
        ambient.color = NSColor(srgbRed: 0.45, green: 0.47, blue: 0.6, alpha: 1)
        ambient.intensity = 520
        let an = SCNNode(); an.light = ambient
        scene.rootNode.addChildNode(an)

        let moon = SCNLight()
        moon.type = .directional
        moon.color = NSColor(srgbRed: 0.75, green: 0.78, blue: 0.95, alpha: 1)
        moon.intensity = 380
        moon.castsShadow = true
        moon.shadowMode = .forward
        moon.shadowColor = NSColor(white: 0, alpha: 0.35)
        moon.shadowRadius = 4
        moon.shadowSampleCount = 8
        moon.shadowMapSize = CGSize(width: 2048, height: 2048)
        moon.orthographicScale = 7
        let mn = SCNNode(); mn.light = moon
        mn.eulerAngles = SCNVector3(-1.0, 0.6, 0)
        scene.rootNode.addChildNode(mn)
    }

    // MARK: - Состояние устройств

    private static func norm(_ s: String?) -> String {
        guard let s else { return "" }
        let base = s.components(separatedBy: " · ").first ?? s
        return base.trimmingCharacters(in: .whitespaces).lowercased()
    }

    private func resolve(room: String, name: String, index: Int, in devices: [HomeStore.DeviceItem]) -> HomeStore.DeviceItem? {
        let matches = devices
            .filter { Self.norm($0.roomName) == Self.norm(room) && Self.norm($0.name) == Self.norm(name) }
            .sorted { $0.id < $1.id }
        return index < matches.count ? matches[index] : nil
    }

    func apply(_ devices: [HomeStore.DeviceItem]) {
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0.35
        defer { SCNTransaction.commit() }

        for (i, d) in plan.devices.enumerated() {
            guard let v = visuals[i] else { continue }
            let item = resolve(room: d.room, name: d.name, index: d.index ?? 0, in: devices)
            linked[i] = item?.id
            var powered = true
            if let powerName = d.power {
                let power = resolve(room: d.room, name: powerName, index: 0, in: devices)
                powerLinked[i] = power?.id
                if let power, power.isOn == false { powered = false }
            }
            let on = (item?.isOn == true) && powered
            let brightness = (item?.brightness ?? 100) / 100
            let (r, g, b) = item?.color?.current?.rgb ?? Palette.kelvinRGB(3000)
            let level = on ? 0.35 + 0.65 * brightness : 0
            let glowColor = NSColor(srgbRed: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: 1)

            for m in v.glow {
                if v.kind == "humidifier" {
                    m.diffuse.contents = on ? NSColor(srgbRed: 0.45, green: 0.75, blue: 1, alpha: 1) : NSColor(white: 0.32, alpha: 1)
                } else {
                    m.diffuse.contents = on
                        ? NSColor(srgbRed: CGFloat(0.35 + 0.65 * r * level), green: CGFloat(0.35 + 0.65 * g * level), blue: CGFloat(0.35 + 0.65 * b * level), alpha: 1)
                        : NSColor(white: item == nil ? 0.18 : 0.32, alpha: 1)
                }
            }
            for (l, base) in v.lights {
                l.color = glowColor
                l.intensity = base * CGFloat(level)
            }
            if !v.curtains.isEmpty {
                // Положение: процент открытия, если штора его умеет, иначе «вкл» = открыты
                // У этих штор процент — насколько они ЗАКРЫТЫ: 10% почти открыты, 90% почти закрыты
                let fraction = v.dragFraction ?? item.flatMap(Self.openPercent).map { 1 - $0 / 100 } ?? (item?.isOn == true ? 1 : 0)
                Self.setCurtains(v, fraction)
            }
            if let fan = v.fan {
                if item?.isOn == true {
                    if fan.action(forKey: "spin") == nil {
                        fan.runAction(.repeatForever(.rotateBy(x: 0, y: 0, z: -2 * .pi, duration: 0.5)), forKey: "spin")
                    }
                } else {
                    fan.removeAction(forKey: "spin")
                }
            }
            v.mist?.birthRate = item?.isOn == true ? 28 : 0
        }
    }

    private static func openPercent(_ item: HomeStore.DeviceItem) -> Double? {
        for c in item.controls { if case .range(let r) = c, r.instance == "open" { return r.value ?? 0 } }
        return nil
    }

    private static func setCurtains(_ v: DeviceVisual, _ fraction: Double) {
        let f = min(1, max(0, fraction))
        for (panel, full) in v.curtains {
            let bunched = max(0.12, 0.25 / full)
            panel.scale = SCNVector3(CGFloat(1 - f * (1 - bunched)), 1, 1)
        }
    }

    // MARK: - Перетаскивание штор

    func curtainIndex(for results: [SCNHitTestResult]) -> Int? {
        guard let i = deviceIndex(for: results), visuals[i]?.kind == "curtains" else { return nil }
        return i
    }

    func isCurtain(_ index: Int) -> Bool { visuals[index]?.kind == "curtains" }

    /// Концы карниза в мировых координатах (с учётом поворота подиума)
    func curtainEnds(_ index: Int) -> (SCNVector3, SCNVector3)? {
        guard let (a, b) = visuals[index]?.curtainEnds else { return nil }
        return (root.convertPosition(a, to: nil), root.convertPosition(b, to: nil))
    }

    func dragCurtain(_ index: Int, fraction: Double) {
        guard let v = visuals[index] else { return }
        v.dragFraction = min(1, max(0, fraction))
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0
        Self.setCurtains(v, v.dragFraction ?? 0)
        SCNTransaction.commit()
        setHover(device: index, room: nil)
    }

    func endCurtainDrag(_ index: Int) {
        guard let v = visuals[index], let fraction = v.dragFraction else { return }
        guard let store, let id = linked[index], let item = store.device(id) else {
            v.dragFraction = nil
            refreshFromStore()
            return
        }
        Task {
            v.dragFraction = nil
            if Self.openPercent(item) != nil {
                await store.setRange(id, instance: "open", value: ((1 - fraction) * 100).rounded())
            } else {
                await store.setPower(id, on: fraction >= 0.5)
            }
        }
    }

    private func highlight(roomID: String?) {
        selectedRoomName = roomID.flatMap { id in store?.rooms.first { $0.id == id }?.name }
        updateFloors()
    }

    private func updateFloors() {
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0.15
        for (room, mats) in floorMaterials {
            let selected = selectedRoomName.map { Self.norm($0) == Self.norm(room) } ?? false
            let hover = hoveredRoom.map { Self.norm($0) == Self.norm(room) } ?? false
            let color: NSColor = selected
                ? NSColor(srgbRed: 0.22, green: 0.14, blue: 0.45, alpha: 1)
                : hover ? NSColor(srgbRed: 0.1, green: 0.07, blue: 0.2, alpha: 1) : .black
            for m in mats { m.emission.contents = color }
        }
        SCNTransaction.commit()
    }

    // MARK: - Подсветка при наведении

    /// Для демо-ролика: устройства-светильники, которые есть в Яндексе (их подсвечиваем по очереди)
    func demoHoverIndices(limit: Int) -> [Int] {
        let lightKinds: Set<String> = ["spots", "ceiling", "pendant", "sconce", "strip", "track", "mirror"]
        return Array(linked.keys.sorted().filter { lightKinds.contains(plan.devices[$0].kind) }.prefix(limit))
    }

    func setHover(device: Int?, room: String?) {
        if device != hovered {
            if let old = hovered { setHighlight(old, false) }
            if let new = device { setHighlight(new, true) }
            hovered = device
        }
        let r = device == nil ? room : nil
        if r != hoveredRoom {
            hoveredRoom = r
            updateFloors()
        }
    }

    private func setHighlight(_ index: Int, _ on: Bool) {
        guard let v = visuals[index] else { return }
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0.15
        v.node.enumerateHierarchy { n, _ in
            for m in n.geometry?.materials ?? [] where !m.colorBufferWriteMask.isEmpty {
                m.emission.contents = on ? Self.hoverColor : NSColor.black
            }
        }
        SCNTransaction.commit()
    }

    func roomName(for results: [SCNHitTestResult]) -> String? {
        guard let w = results.first?.worldCoordinates else { return nil }
        let l = root.convertPosition(w, from: nil)
        return room(at: Double(l.x) + center.x, Double(l.z) + center.y)
    }

    // MARK: - Камера

    func setAspect(_ a: CGFloat) {
        guard a.isFinite, a > 0, abs(a - aspect) > 0.001 else { return }
        aspect = a
        updateCamera()
    }

    /// Подиум: квартира крутится вокруг вертикальной оси, камера стоит на месте
    func rotate(by delta: Double) {
        guard !topView else { return }
        yaw += delta
        updateCamera()
    }

    /// Инерция после броска мышью: докручиваем с замедлением
    func fling(velocity: Double) {
        guard !topView, abs(velocity) > 60 else { return }
        let extra = max(-1.6, min(1.6, velocity * 0.012 * 0.22))
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0.8
        SCNTransaction.animationTimingFunction = CAMediaTimingFunction(controlPoints: 0.15, 0.6, 0.3, 1)
        yaw += extra
        updateCamera()
        SCNTransaction.commit()
    }

    func toggleTopView() {
        topView.toggle()
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0.5
        SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        updateCamera()
        SCNTransaction.commit()
    }

    func resetView() {
        topView = false
        // Кратчайший путь к исходному ракурсу
        let full = 2 * Double.pi
        yaw = yaw - full * ((yaw - Self.defaultYaw) / full).rounded()
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0.5
        SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        yaw = Self.defaultYaw
        updateCamera()
        SCNTransaction.commit()
    }

    private func updateCamera() {
        // Камера неподвижна: наклон фиксированный, в виде сверху — почти вертикально
        let top = topView && !snapshotMode
        let elevation = top ? 1.5 : 0.98
        let spin = top ? 0.0 : yaw
        root.eulerAngles.y = CGFloat(-spin)

        let dist = 30.0
        let target = SIMD3<Double>(0, 0.7, 0)
        let dir = SIMD3(0, sin(elevation), cos(elevation))
        let pos = target + dir * dist
        cameraNode.position = SCNVector3(CGFloat(pos.x), CGFloat(pos.y), CGFloat(pos.z))
        cameraNode.look(at: SCNVector3(CGFloat(target.x), CGFloat(target.y), CGFloat(target.z)))

        // Масштаб постоянный: квартира влезает в окно при любом повороте подиума
        let f = -dir
        let right = simd_normalize(simd_cross(f, SIMD3(0, 1, 0)))
        let up = simd_cross(right, f)
        var maxX = 0.0, maxY = 0.0
        let spins = top ? [0.0] : stride(from: 0.0, to: 2 * Double.pi, by: Double.pi / 18).map { $0 }
        for a in spins {
            for x in [extent.x0, extent.x1] { for z in [extent.z0, extent.z1] { for y in [-0.2, H] {
                let lx = x - center.x, lz = z - center.y
                let c = SIMD3(lx * cos(a) + lz * sin(a), y, -lx * sin(a) + lz * cos(a)) - target
                maxX = max(maxX, abs(simd_dot(c, right)))
                maxY = max(maxY, abs(simd_dot(c, up)))
            } } }
        }
        cameraNode.camera?.orthographicScale = max(maxY, maxX / Double(aspect)) * 1.03

        // Стены, повёрнутые к камере, срезаем — видно, что внутри
        let horizontal = SIMD2(sin(spin), cos(spin))
        SCNTransaction.begin()
        SCNTransaction.animationDuration = snapshotMode ? 0 : 0.2
        for (node, normal) in cutWalls {
            let facing = !top && simd_dot(normal, horizontal) > 0.2
            node.scale = SCNVector3(1, facing ? CGFloat(0.12 / H) : 1, 1)
        }
        SCNTransaction.commit()
    }

    // MARK: - Снимок для разработки

    /// Рендер карты в PNG (прозрачный фон) — чтобы оценивать вид без открытия панели.
    func writePreview(to url: URL, size: CGSize = CGSize(width: 1100, height: 900), yawOffset: Double = 0) {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = scene
        renderer.pointOfView = cameraNode
        let oldAspect = aspect, oldYaw = yaw
        aspect = size.width / size.height
        yaw += yawOffset
        updateCamera()
        let image = renderer.snapshot(atTime: CACurrentMediaTime(), with: size, antialiasingMode: .multisampling4X)
        aspect = oldAspect
        yaw = oldYaw
        updateCamera()
        if let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: url)
        }
    }

    // MARK: - Снимок для виджета

    struct WidgetSpot {
        /// id плитки (для объединённых устройств — id группы)
        let id: String
        /// Положение на картинке: 0…1 от левого верхнего угла
        let x: Double
        let y: Double
    }

    /// Карта в исходном ракурсе (как при открытии панели) и точки устройств на ней — для виджета «Квартира».
    func widgetSnapshot(size: CGSize) -> (png: Data, spots: [WidgetSpot])? {
        guard let device = MTLCreateSystemDefaultDevice(), let store else { return nil }
        let renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = scene
        renderer.pointOfView = cameraNode

        let oldAspect = aspect, oldYaw = yaw
        snapshotMode = true
        aspect = size.width / size.height
        yaw = Self.defaultYaw
        updateCamera()

        let image = renderer.snapshot(atTime: CACurrentMediaTime(), with: size, antialiasingMode: .multisampling4X)

        // Где на картинке каждое устройство: ортографическая проекция главной точки из плана
        var spots: [WidgetSpot] = []
        if let scale = cameraNode.camera?.orthographicScale, scale > 0 {
            for (i, d) in plan.devices.enumerated() {
                guard d.pos.count == 2, let id = linked[i],
                      let node = root.childNode(withName: "device:\(i)", recursively: true) else { continue }
                let (mn, mx) = node.boundingBox
                let mid = SCNVector3((mn.x + mx.x) / 2, (mn.y + mx.y) / 2, (mn.z + mx.z) / 2)
                let y = Double(node.convertPosition(mid, to: root).y)
                let world = root.convertPosition(p(d.pos[0], y, d.pos[1]), to: nil)
                let local = cameraNode.convertPosition(world, from: nil)
                let u = 0.5 + Double(local.x) / (scale * Double(aspect)) / 2
                let v = 0.5 - Double(local.y) / scale / 2
                guard (0.02...0.98).contains(u), (0.02...0.98).contains(v) else { continue }
                spots.append(WidgetSpot(id: store.displayID(for: id), x: u, y: v))
            }
        }

        aspect = oldAspect
        yaw = oldYaw
        updateCamera()
        snapshotMode = false

        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return nil }
        return (png, spots)
    }

    // MARK: - Мышь

    func deviceIndex(for results: [SCNHitTestResult]) -> Int? {
        for r in results {
            var n: SCNNode? = r.node
            while let cur = n {
                if let name = cur.name, name.hasPrefix("device:"), let i = Int(name.dropFirst(7)) { return i }
                n = cur.parent
            }
        }
        return nil
    }

    /// Подпись для подсказки над картой
    func label(for index: Int) -> String {
        let d = plan.devices[index]
        guard let store, let id = linked[index], let raw = store.device(id) else { return "\(d.name) · не найдено в Яндексе" }
        let item = store.device(store.displayID(for: id)) ?? raw
        var state = item.isOn == true ? "вкл" : "выкл"
        if item.id == raw.id, let pid = powerLinked[index], let p = store.device(pid), p.isOn == false { state = "питание выкл" }
        if item.isOn == true, let b = item.brightness { state += " · \(Format.number(b))%" }
        if d.kind == "curtains" {
            if let f = visuals[index]?.dragFraction {
                state = "закрыть на \(Int(((1 - f) * 100).rounded()))%"
            } else if let percent = Self.openPercent(item) {
                state = percent <= 0 ? "открыты" : percent >= 100 ? "закрыты" : "закрыты на \(Format.number(percent))%"
            } else {
                state = item.isOn == true ? "открыты" : "закрыты"
            }
        }
        return "\(item.name) · \(d.room) · \(state)"
    }

    /// Клик по модели: лампа — переключить, пол — выбрать комнату
    func click(_ results: [SCNHitTestResult], openDetail: (String) -> Void) {
        guard let store else { return }
        if let i = deviceIndex(for: results) {
            guard let id = linked[i], let item = store.device(id) else { return }
            // Лампа в составе объединённого устройства — переключаем всё устройство
            let displayID = store.displayID(for: id)
            if displayID != id {
                Task { await store.toggle(displayID) }
                return
            }
            if let pid = powerLinked[i], let power = store.device(pid) {
                let lit = item.isOn == true && power.isOn == true
                Task {
                    if lit {
                        await store.setPower(pid, on: false)
                    } else {
                        // Без питания лампа не в сети: включаем питание, она загорится сама
                        if power.isOn != true { await store.setPower(pid, on: true) }
                        else if item.isOn != true { await store.setPower(id, on: true) }
                    }
                }
            } else if item.isOn != nil {
                Task { await store.toggle(id) }
            } else {
                openDetail(id)
            }
            return
        }
        guard let hit = results.first else {
            store.selectedRoomID = nil
            return
        }
        let w = root.convertPosition(hit.worldCoordinates, from: nil)
        let x = Double(w.x) + center.x, z = Double(w.z) + center.y
        guard let name = room(at: x, z),
              let roomID = store.rooms.first(where: { Self.norm($0.name) == Self.norm(name) })?.id else { return }
        store.selectedRoomID = store.selectedRoomID == roomID ? nil : roomID
    }

    /// Двойной клик или правый клик — открыть карточку устройства
    func open(_ results: [SCNHitTestResult]) -> String? {
        guard let i = deviceIndex(for: results) else { return nil }
        return linked[i]
    }
}
