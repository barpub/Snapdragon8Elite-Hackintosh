import AppKit
import SceneKit
import QuartzCore

/// Mode 2: Procedural PBR 3D Xiaomi Focus Pen (White & Gold / Obsidian Black /
/// Titanium Silver) & Xiaomi Smart Pen 2nd Gen built with SceneKit.
/// - D-shaped barrel with real flat magnetic face & smooth chamfer
/// - Satin matte body with champagne-gold nib collar & tail accent rings
/// - Sculpted 3-button side cluster (Spotlight / Primary / Secondary) on Focus Pen
/// - Crisp `xiaomi` wordmark texture along the flat magnetic face
/// - Equirectangular studio softbox environment lighting for authentic rolling specular reflections
/// - Idles completely paused (`rendersContinuously = false`, `isPlaying = false`) -> 0% idle GPU/CPU
final class Stylus3DView: NSView, StylusHeroProtocol {
    var view: NSView { self }

    private let scnView: SCNView
    private let scene = SCNScene()
    private let cameraNode = SCNNode()
    private let pencilPivot = SCNNode()
    private let keyLightNode = SCNNode()
    private let fillLightNode = SCNNode()
    private let rimLightNode = SCNNode()
    private let topStripLightNode = SCNNode()
    private let shadowFloorNode = SCNNode()

    private var barrelMaterial: SCNMaterial!
    private var flatFaceMaterial: SCNMaterial!
    private var chromeMaterial: SCNMaterial!
    private var tailCapMaterial: SCNMaterial!
    private var tailInsertMaterial: SCNMaterial!
    private var nibMaterial: SCNMaterial!
    private var xiaomiButtonMaterial: SCNMaterial!

    private var builtInPencilNode: SCNNode!
    private var xiaomiButtonsNode: SCNNode!
    private var customModelNode: SCNNode?
    private var currentModelPreset: StylusModelPreset = .xiaomiFocusPenWhite
    private var currentColorPreset: StylusColorPreset = .pearlWhite
    private var currentWordmark: String = "__unset__"
    private var loadedCustomModelPath: String = "__unset__"
    private var loadedCustomModelScale: Double = 1.0

    private var isActiveAnimating = false
    private var motionSpeed: CGFloat = 1.0
    private var enableSpin: Bool = true
    private var spinTurns: CGFloat = 1.04
    private var displayLink: CADisplayLink?
    private var lastFrameTimestamp: CFTimeInterval = 0
    private var pendingWobbleTimers: [DispatchWorkItem] = []

    // Retargetable Wave springs preserving position & angular velocity across rapid re-attach/detach
    private var posX = ScalarSpringChannel(value: 0, target: 0, spring: WaveSpring(dampingRatio: 0.86, response: 0.56), epsilon: 0.0008)
    private var posY = ScalarSpringChannel(value: 0, target: 0, spring: WaveSpring(dampingRatio: 0.86, response: 0.52), epsilon: 0.0008)
    private var posZ = ScalarSpringChannel(value: 0, target: 0, spring: WaveSpring(dampingRatio: 0.86, response: 0.56), epsilon: 0.0008)
    private var rotX = ScalarSpringChannel(value: 0, target: 0, spring: WaveSpring(dampingRatio: 0.82, response: 0.72), epsilon: 0.0012)
    private var rotY = ScalarSpringChannel(value: 0, target: 0, spring: WaveSpring(dampingRatio: 0.84, response: 0.62), epsilon: 0.0012)
    private var rotZ = ScalarSpringChannel(value: 0, target: 0, spring: WaveSpring(dampingRatio: 0.74, response: 0.42), epsilon: 0.0012)
    private var uniScale = ScalarSpringChannel(value: 1, target: 1, spring: WaveSpring(dampingRatio: 0.85, response: 0.50), epsilon: 0.0008)

    private var allSpringsSettled: Bool {
        posX.isSettled && posY.isSettled && posZ.isSettled &&
        rotX.isSettled && rotY.isSettled && rotZ.isSettled &&
        uniScale.isSettled
    }

    // Shared procedural PBR textures (created once per process)
    private static let sharedTextures: ProceduralTextures = ProceduralTextures.generate()

    override init(frame frameRect: NSRect) {
        scnView = SCNView(frame: frameRect, options: [
            SCNView.Option.preferredRenderingAPI.rawValue: SCNRenderingAPI.metal.rawValue
        ])
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false

        scnView.wantsLayer = true
        scnView.backgroundColor = .clear
        scnView.antialiasingMode = .multisampling4X
        scnView.autoenablesDefaultLighting = false
        scnView.isPlaying = false
        scnView.rendersContinuously = false
        scnView.preferredFramesPerSecond = 60
        scnView.allowsCameraControl = false
        scnView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scnView)

        NSLayoutConstraint.activate([
            scnView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scnView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scnView.topAnchor.constraint(equalTo: topAnchor),
            scnView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        setupScene()
        updateAppearanceShadow()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func setupScene() {
        scnView.scene = scene
        scene.background.contents = NSColor.clear
        scene.lightingEnvironment.contents = Self.sharedTextures.studioEnv
        scene.lightingEnvironment.intensity = 1.35

        // Crisp telephoto camera locked to horizontal FOV so 3D pencil fills hero width 1:1 with 2D photo
        let camera = SCNCamera()
        camera.projectionDirection = .horizontal
        camera.fieldOfView = 15.0
        camera.zNear = 1.0
        camera.zFar = 60.0
        camera.wantsHDR = false
        cameraNode.camera = camera
        // pencil half-length = 3.10; tan(7.5 deg) = 0.13165; match 2D visible width (~228 pt inside 250 pt heroFrame) -> z = 25.8
        cameraNode.position = SCNVector3(0.0, 0.22, 25.8)
        cameraNode.look(at: SCNVector3(0.0, 0.0, 0.0))
        scene.rootNode.addChildNode(cameraNode)

        // Build procedural OPPO Pencil 2 Pro geometry
        buildMaterials()
        builtInPencilNode = buildPencilNode()
        pencilPivot.addChildNode(builtInPencilNode)
        applyBuiltInStyle(model: .xiaomiFocusPenWhite, colorPreset: .pearlWhite, wordmark: "")
        // Slight elegant rest tilt so the flat magnetic face & oppo logo catch overhead studio sheen
        pencilPivot.eulerAngles = SCNVector3(0.0, 0.0, 0.0)
        scene.rootNode.addChildNode(pencilPivot)

        // 3-point + top softbox strip lighting rig
        let keyLight = SCNLight()
        keyLight.type = .directional
        keyLight.intensity = 1150
        keyLight.color = NSColor(white: 0.99, alpha: 1.0)
        keyLightNode.light = keyLight
        keyLightNode.eulerAngles = SCNVector3(-0.62, 0.28, 0.0)
        scene.rootNode.addChildNode(keyLightNode)

        let topStrip = SCNLight()
        topStrip.type = .directional
        topStrip.intensity = 720
        topStrip.color = NSColor(red: 0.94, green: 0.96, blue: 1.0, alpha: 1.0)
        topStripLightNode.light = topStrip
        topStripLightNode.eulerAngles = SCNVector3(-1.32, -0.10, 0.0)
        scene.rootNode.addChildNode(topStripLightNode)

        let fillLight = SCNLight()
        fillLight.type = .directional
        fillLight.intensity = 420
        fillLight.color = NSColor(red: 0.88, green: 0.92, blue: 1.0, alpha: 1.0)
        fillLightNode.light = fillLight
        fillLightNode.eulerAngles = SCNVector3(0.55, -0.35, 0.0)
        scene.rootNode.addChildNode(fillLightNode)

        let rimLight = SCNLight()
        rimLight.type = .directional
        rimLight.intensity = 680
        rimLight.color = NSColor(white: 1.0, alpha: 1.0)
        rimLightNode.light = rimLight
        rimLightNode.eulerAngles = SCNVector3(0.85, Float.pi * 0.92, 0.0)
        scene.rootNode.addChildNode(rimLightNode)

        // Subtle soft ground shadow card under the slim barrel (no heavy real-time shadow map cost!)
        let shadowPlane = SCNPlane(width: 6.3, height: 0.56)
        let shadowMat = SCNMaterial()
        shadowMat.diffuse.contents = Self.sharedTextures.contactShadow
        shadowMat.lightingModel = .constant
        shadowMat.writesToDepthBuffer = false
        shadowMat.readsFromDepthBuffer = true
        shadowPlane.materials = [shadowMat]
        shadowFloorNode.geometry = shadowPlane
        shadowFloorNode.position = SCNVector3(0.0, -0.23, -0.22)
        scene.rootNode.addChildNode(shadowFloorNode)
    }

    private func buildMaterials() {
        let tex = Self.sharedTextures

        // Curved body: silky velvet-matte black fine micro-pebble texture
        barrelMaterial = SCNMaterial()
        barrelMaterial.lightingModel = .physicallyBased
        barrelMaterial.diffuse.contents = tex.pebbleAlbedo
        barrelMaterial.normal.contents = tex.pebbleNormal
        barrelMaterial.normal.intensity = 0.18
        barrelMaterial.roughness.contents = tex.pebbleRoughness
        barrelMaterial.metalness.contents = 0.08
        barrelMaterial.clearCoat.contents = 0.04
        barrelMaterial.clearCoatRoughness.contents = 0.72
        barrelMaterial.diffuse.wrapS = .repeat
        barrelMaterial.diffuse.wrapT = .repeat
        barrelMaterial.normal.wrapS = .repeat
        barrelMaterial.normal.wrapT = .repeat

        // Flat magnetic face: smoother satin charcoal with crisp upright `oppo` logo on left
        flatFaceMaterial = SCNMaterial()
        flatFaceMaterial.lightingModel = .physicallyBased
        flatFaceMaterial.diffuse.contents = tex.flatFaceAlbedo
        flatFaceMaterial.roughness.contents = 0.42
        flatFaceMaterial.metalness.contents = 0.12
        flatFaceMaterial.clearCoat.contents = 0.05
        flatFaceMaterial.clearCoatRoughness.contents = 0.58

        // Tail chrome / brushed silver metallic seam ring
        chromeMaterial = SCNMaterial()
        chromeMaterial.lightingModel = .physicallyBased
        chromeMaterial.diffuse.contents = NSColor(red: 0.84, green: 0.86, blue: 0.90, alpha: 1.0)
        chromeMaterial.metalness.contents = 0.96
        chromeMaterial.roughness.contents = 0.16

        // Separate tail cap material (allows OPPO Pencil 2R / 3 flush white caps & Pencil 1 metallic band)
        tailCapMaterial = SCNMaterial()
        tailCapMaterial.lightingModel = .physicallyBased
        tailCapMaterial.diffuse.contents = NSColor(red: 0.84, green: 0.86, blue: 0.90, alpha: 1.0)
        tailCapMaterial.metalness.contents = 0.96
        tailCapMaterial.roughness.contents = 0.16

        tailInsertMaterial = SCNMaterial()
        tailInsertMaterial.lightingModel = .physicallyBased
        tailInsertMaterial.diffuse.contents = NSColor(red: 0.09, green: 0.095, blue: 0.105, alpha: 1.0)
        tailInsertMaterial.metalness.contents = 0.06
        tailInsertMaterial.roughness.contents = 0.46

        // Replaceable nib & dark charcoal end face
        nibMaterial = SCNMaterial()
        nibMaterial.lightingModel = .physicallyBased
        nibMaterial.diffuse.contents = NSColor(red: 0.09, green: 0.095, blue: 0.105, alpha: 1.0)
        nibMaterial.metalness.contents = 0.06
        nibMaterial.roughness.contents = 0.46

        // Sculpted low-profile side buttons on Xiaomi Focus Pen (Focus / Primary / Secondary)
        xiaomiButtonMaterial = SCNMaterial()
        xiaomiButtonMaterial.lightingModel = .physicallyBased
        xiaomiButtonMaterial.diffuse.contents = NSColor(red: 0.93, green: 0.934, blue: 0.94, alpha: 1.0)
        xiaomiButtonMaterial.metalness.contents = 0.05
        xiaomiButtonMaterial.roughness.contents = 0.34
    }

    private func buildPencilNode() -> SCNNode {
        let root = SCNNode()

        // Exact proportions measured from opaque bounding box of oppo_pencil_2_pro.png (1034x56 -> 18.46:1)
        // Total length: -3.100 .. +3.100 (6.200) -> Diameter = 0.336 -> R = 0.168
        let R: Float = 0.168
        let flatDist: Float = 0.158 // flat magnetic face height toward +Z camera (chord ~ 0.115 high)
        let radialSegs = 64

        // 1. Tail silver metallic chamfered cap (frac 0.000..0.007 -> x: -3.100 to -3.056)
        let tailRings: [(x: Float, r: Float, flatMix: Float)] = [
            (-3.100, 0.000, 0.0),
            (-3.095, 0.106, 0.0),
            (-3.084, 0.152, 0.25),
            (-3.070, 0.165, 0.72),
            (-3.056, R, 0.96)
        ]
        let tailNode = SCNNode(geometry: makeLoftedDBody(rings: tailRings, radius: R, flatDist: flatDist, radialSegs: radialSegs, material: tailCapMaterial, uvLength: 0.14))
        root.addChildNode(tailNode)

        // Subtle tail end insert facing left
        let tailInsert = SCNCylinder(radius: 0.102, height: 0.016)
        tailInsert.radialSegmentCount = 40
        tailInsert.materials = [tailInsertMaterial]
        let insertNode = SCNNode(geometry: tailInsert)
        insertNode.eulerAngles = SCNVector3(0, 0, Float.pi / 2)
        insertNode.position = SCNVector3(-3.096, 0, 0)
        root.addChildNode(insertNode)

        // 2. Main D-shaped barrel (curved micro-pebble shell, flat section x: -3.056 to +2.499, cone to +2.920)
        let barrelRings: [(x: Float, r: Float, flatMix: Float)] = [
            (-3.056, R, 1.0),
            (-3.010, R, 1.0),
            (-1.200, R, 1.0),
            (0.600, R, 1.0),
            (2.430, R, 1.0),
            (2.499, R * 0.996, 0.88), // frac 0.903: start of taper cone
            (2.580, R * 0.910, 0.45),
            (2.670, R * 0.790, 0.12),
            (2.760, R * 0.660, 0.0),
            (2.850, R * 0.535, 0.0),
            (2.920, 0.072, 0.0)       // frac 0.971: meets silver nib seam ring
        ]
        let barrelNode = SCNNode(geometry: makeLoftedDBody(rings: barrelRings, radius: R, flatDist: flatDist, radialSegs: radialSegs, material: barrelMaterial, uvLength: 6.0))
        root.addChildNode(barrelNode)

        // 3. Satin flat magnetic strip carrying upright `oppo` wordmark (frac 0.010..0.902 -> x: -3.038 to +2.492)
        // Strip dimensions: 5.530 x 0.108 (51.2:1) matching 2048x40 texture (51.2:1)
        let flatW: Float = 0.054
        let stripNode = SCNNode(geometry: makeFlatMagneticStrip(xStart: -3.038, xEnd: 2.492, flatDist: flatDist + 0.0018, radius: R, halfWidthMax: flatW))
        stripNode.geometry?.materials = [flatFaceMaterial]
        root.addChildNode(stripNode)

        // 3b. Three signature low-profile sculpted buttons on Xiaomi Focus Pen flat magnetic face
        // (Focus/Spotlight button + Primary Write button + Secondary Screenshot button)
        let buttonsRoot = SCNNode()
        let buttonSpecs: [(x: Float, w: Float)] = [
            (0.86, 0.23),
            (1.36, 0.19),
            (1.76, 0.19)
        ]
        for spec in buttonSpecs {
            let box = SCNBox(width: CGFloat(spec.w), height: 0.044, length: 0.014, chamferRadius: 0.012)
            box.materials = [xiaomiButtonMaterial]
            let btnNode = SCNNode(geometry: box)
            btnNode.position = SCNVector3(spec.x, 0.0, flatDist + 0.0032)
            buttonsRoot.addChildNode(btnNode)
        }
        xiaomiButtonsNode = buttonsRoot
        root.addChildNode(buttonsRoot)

        // 4. Tiny metallic seam ring between cone and replaceable nib (frac 0.971..0.973 -> x: 2.920 to 2.934)
        let seamRings: [(x: Float, r: Float, flatMix: Float)] = [
            (2.920, 0.0725, 0.0),
            (2.927, 0.0735, 0.0),
            (2.934, 0.0705, 0.0)
        ]
        let seamNode = SCNNode(geometry: makeLoftedDBody(rings: seamRings, radius: 0.0735, flatDist: 1.0, radialSegs: 40, material: chromeMaterial, uvLength: 0.06))
        root.addChildNode(seamNode)

        // 5. Replaceable matte black conical nib with rounded tip (frac 0.973..1.000 -> x: 2.934 to 3.100)
        let nibRings: [(x: Float, r: Float, flatMix: Float)] = [
            (2.934, 0.0695, 0.0),
            (2.990, 0.0550, 0.0),
            (3.045, 0.0390, 0.0),
            (3.076, 0.0280, 0.0),
            (3.092, 0.0170, 0.0),
            (3.098, 0.0080, 0.0),
            (3.100, 0.0000, 0.0)
        ]
        let nibNode = SCNNode(geometry: makeLoftedDBody(rings: nibRings, radius: 0.070, flatDist: 1.0, radialSegs: 40, material: nibMaterial, uvLength: 0.25))
        root.addChildNode(nibNode)

        return root
    }

    /// Generates a smooth D-shaped cross-section loft along X, flattening toward +Z (facing the camera at rest).
    private func makeLoftedDBody(
        rings: [(x: Float, r: Float, flatMix: Float)],
        radius: Float,
        flatDist: Float,
        radialSegs: Int,
        material: SCNMaterial,
        uvLength: Float
    ) -> SCNGeometry {
        var vertices: [SCNVector3] = []
        var normals: [SCNVector3] = []
        var uvs: [CGPoint] = []
        var indices: [UInt32] = []

        let ringCount = rings.count
        let stride = radialSegs + 1
        let xMin = rings.first?.x ?? 0
        let xSpan = max(0.001, (rings.last?.x ?? 1) - xMin)

        for (ri, ring) in rings.enumerated() {
            let u = CGFloat((ring.x - xMin) / xSpan) * CGFloat(uvLength)
            let localFlat = flatDist * (ring.r / max(0.001, radius))

            // Tangent-aware slope for smooth normals along taper
            let prev = rings[max(0, ri - 1)]
            let next = rings[min(ringCount - 1, ri + 1)]
            let dx = max(0.0001, next.x - prev.x)
            let dr = next.r - prev.r
            let slope = -dr / dx

            for si in 0...radialSegs {
                let t = Float(si) / Float(radialSegs)
                let angle = t * Float.pi * 2.0
                let cy = sin(angle)
                let cz = cos(angle)

                let py = cy * ring.r
                var pz = cz * ring.r
                var ny = cy
                var nz = cz

                if ring.flatMix > 0.001 && pz > localFlat {
                    // Blend smoothly from circular arc to flat magnetic chord
                    let flatZ = localFlat
                    let edgeBlend = ring.flatMix
                    pz = pz * (1.0 - edgeBlend) + flatZ * edgeBlend
                    let flatFactor = min(1.0, (cos(angle) * ring.r - localFlat) / max(0.001, ring.r * 0.08))
                    ny = cy * (1.0 - edgeBlend * flatFactor * 0.92)
                    nz = cz * (1.0 - edgeBlend * flatFactor * 0.92) + edgeBlend * flatFactor * 0.92
                }

                // Slight smooth bevel on the side edge of the flat face
                let nVec = SCNVector3(slope * 0.55, ny, nz)
                let len = sqrt(nVec.x * nVec.x + nVec.y * nVec.y + nVec.z * nVec.z)
                let norm = len > 0.0001 ? SCNVector3(nVec.x / len, nVec.y / len, nVec.z / len) : SCNVector3(0, 0, 1)

                vertices.append(SCNVector3(ring.x, py, pz))
                normals.append(norm)
                uvs.append(CGPoint(x: u * 1.45, y: CGFloat(t) * 2.2))
            }
        }

        for ri in 0..<(ringCount - 1) {
            let rowA = ri * stride
            let rowB = (ri + 1) * stride
            for si in 0..<radialSegs {
                let a = UInt32(rowA + si)
                let b = UInt32(rowA + si + 1)
                let c = UInt32(rowB + si)
                let d = UInt32(rowB + si + 1)
                indices.append(a)
                indices.append(c)
                indices.append(b)
                indices.append(b)
                indices.append(c)
                indices.append(d)
            }
        }

        let vSrc = SCNGeometrySource(vertices: vertices)
        let nSrc = SCNGeometrySource(normals: normals)
        let tSrc = SCNGeometrySource(textureCoordinates: uvs)
        let el = SCNGeometryElement(indices: indices, primitiveType: .triangles)
        let geom = SCNGeometry(sources: [vSrc, nSrc, tSrc], elements: [el])
        geom.materials = [material]
        return geom
    }

    /// Curved-end satin magnetic strip sitting flush on the D-shaped flat face carrying the `oppo` logo.
    private func makeFlatMagneticStrip(xStart: Float, xEnd: Float, flatDist: Float, radius: Float, halfWidthMax: Float) -> SCNGeometry {
        let segsX = 48
        var vertices: [SCNVector3] = []
        var normals: [SCNVector3] = []
        var uvs: [CGPoint] = []
        var indices: [UInt32] = []

        let length = xEnd - xStart
        for i in 0...segsX {
            let u = Float(i) / Float(segsX)
            let x = xStart + u * length

            // Taper slightly at both ends just like OPPO Pencil 2 Pro's pill-shaped flat face
            let endTaper: Float
            if u < 0.032 {
                let k = u / 0.032
                endTaper = sqrt(max(0.08, k))
            } else if u > 0.935 {
                let k = (1.0 - u) / 0.065
                endTaper = max(0.0, sin(k * Float.pi * 0.5))
            } else {
                endTaper = 1.0
            }
            let hw = halfWidthMax * endTaper

            vertices.append(SCNVector3(x, -hw, flatDist))
            normals.append(SCNVector3(0, 0, 1))
            uvs.append(CGPoint(x: CGFloat(u), y: 1.0))

            vertices.append(SCNVector3(x, hw, flatDist))
            normals.append(SCNVector3(0, 0, 1))
            uvs.append(CGPoint(x: CGFloat(u), y: 0.0))
        }

        for i in 0..<segsX {
            let a = UInt32(i * 2)
            let b = UInt32(i * 2 + 1)
            let c = UInt32(i * 2 + 2)
            let d = UInt32(i * 2 + 3)
            indices.append(a)
            indices.append(c)
            indices.append(b)
            indices.append(b)
            indices.append(c)
            indices.append(d)
        }

        let vSrc = SCNGeometrySource(vertices: vertices)
        let nSrc = SCNGeometrySource(normals: normals)
        let tSrc = SCNGeometrySource(textureCoordinates: uvs)
        let el = SCNGeometryElement(indices: indices, primitiveType: .triangles)
        return SCNGeometry(sources: [vSrc, nSrc, tSrc], elements: [el])
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearanceShadow()
    }

    func updateAppearanceShadow() {
        if isDarkAppearance {
            scene.lightingEnvironment.intensity = 1.15
            keyLightNode.light?.intensity = 960
            topStripLightNode.light?.intensity = 860
            fillLightNode.light?.intensity = 280
            rimLightNode.light?.intensity = 760
            rimLightNode.light?.color = NSColor(red: 0.90, green: 0.94, blue: 1.0, alpha: 1.0)
            shadowFloorNode.opacity = 0.0 // Dark capsule uses rim light instead of floor shadow
        } else {
            scene.lightingEnvironment.intensity = 1.05
            keyLightNode.light?.intensity = 940
            topStripLightNode.light?.intensity = 720
            fillLightNode.light?.intensity = 340
            rimLightNode.light?.intensity = 420
            rimLightNode.light?.color = NSColor(white: 1.0, alpha: 1.0)
            shadowFloorNode.opacity = 0.14
        }
        scnView.setNeedsDisplay(scnView.bounds)
    }

    private func cancelWobbleSequence() {
        pendingWobbleTimers.forEach { $0.cancel() }
        pendingWobbleTimers.removeAll()
    }

    private func startSpringLoop() {
        isActiveAnimating = true
        scnView.isPlaying = true
        scnView.rendersContinuously = true

        guard displayLink == nil else { return }
        let link = self.displayLink(target: self, selector: #selector(handleSpringFrame(_:)))
        lastFrameTimestamp = 0
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopSpringLoop() {
        displayLink?.invalidate()
        displayLink = nil
        lastFrameTimestamp = 0
        isActiveAnimating = false
        scnView.isPlaying = false
        scnView.rendersContinuously = false
        scnView.setNeedsDisplay(scnView.bounds)
    }

    private func applySpringStateToPivot() {
        pencilPivot.position = SCNVector3(Float(posX.value), Float(posY.value), Float(posZ.value))
        pencilPivot.eulerAngles = SCNVector3(Float(rotX.value), Float(rotY.value), Float(rotZ.value))
        let s = Float(max(0.1, uniScale.value))
        pencilPivot.scale = SCNVector3(s, s, s)
    }

    @objc private func handleSpringFrame(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt: TimeInterval
        if lastFrameTimestamp == 0 {
            dt = 1.0 / 60.0
        } else {
            dt = max(1.0 / 240.0, min(0.05, now - lastFrameTimestamp))
        }
        lastFrameTimestamp = now

        posX.step(dt: dt)
        posY.step(dt: dt)
        posZ.step(dt: dt)
        rotX.step(dt: dt)
        rotY.step(dt: dt)
        rotZ.step(dt: dt)
        uniScale.step(dt: dt)

        applySpringStateToPivot()

        if allSpringsSettled && pendingWobbleTimers.isEmpty {
            // Normalize exact multiples of 2pi so future retargets never drift across dozens of attaches
            let twoPi = CGFloat.pi * 2.0
            let normalized = rotX.value.truncatingRemainder(dividingBy: twoPi)
            rotX.snap(to: abs(normalized) < 0.002 ? 0 : normalized)
            applySpringStateToPivot()
            stopSpringLoop()
        }
    }

    deinit {
        cancelWobbleSequence()
        displayLink?.invalidate()
    }

    func configureMotion(speed: Double, enableSpin: Bool, spinTurns: Double) {
        self.motionSpeed = CGFloat(max(0.6, min(1.6, speed)))
        self.enableSpin = enableSpin
        self.spinTurns = CGFloat(max(0.0, min(2.0, spinTurns)))
    }

    func applyStylusCustomization(_ settings: BannerSettings) {
        let resolvedPath = Stylus2DView.resolveExpandedPath(settings.custom3DModelPath)
        let targetScale = max(0.50, min(1.50, settings.custom3DModelScale))

        if settings.stylusModel != currentModelPreset ||
            settings.stylusColorPreset != currentColorPreset ||
            settings.custom3DWordmark != currentWordmark {
            applyBuiltInStyle(
                model: settings.stylusModel,
                colorPreset: settings.stylusColorPreset,
                wordmark: settings.custom3DWordmark
            )
        }

        if resolvedPath != loadedCustomModelPath || abs(targetScale - loadedCustomModelScale) > 0.001 {
            loadCustomModel(path: resolvedPath, scaleMultiplier: targetScale)
        }

        scnView.setNeedsDisplay(scnView.bounds)
    }

    private func applyBuiltInStyle(model: StylusModelPreset, colorPreset: StylusColorPreset, wordmark: String) {
        currentModelPreset = model
        currentColorPreset = colorPreset
        currentWordmark = wordmark
        let tex = Self.sharedTextures

        let trimmed = wordmark.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedWord: String
        if trimmed.lowercased() == "none" {
            resolvedWord = ""
        } else if trimmed.isEmpty {
            if model == .oppoPencil2Pro {
                resolvedWord = (colorPreset == .graphite) ? "oppo" : ""
            } else {
                resolvedWord = model.defaultWordmark
            }
        } else {
            resolvedWord = trimmed
        }

        func setStrip(top: NSColor, mid: NSColor, bot: NSColor, rough: CGFloat, metal: CGFloat, wordColor: NSColor, useSharedOppo: Bool = false) {
            flatFaceMaterial.roughness.contents = rough
            flatFaceMaterial.metalness.contents = metal
            if useSharedOppo && resolvedWord == "oppo" {
                flatFaceMaterial.diffuse.contents = tex.flatFaceAlbedo
            } else {
                flatFaceMaterial.diffuse.contents = ProceduralTextures.makeFlatFaceTexture(
                    width: 2048,
                    height: 40,
                    topColor: top,
                    midColor: mid,
                    botColor: bot,
                    wordmark: resolvedWord,
                    wordColor: wordColor
                )
            }
        }

        // Helper for shared color-override path (used when model == .oppoPencil2Pro)
        func applyOppo2ProColorOverride(_ preset: StylusColorPreset) {
            switch preset {
            case .graphite:
                barrelMaterial.diffuse.contents = tex.pebbleAlbedo
                barrelMaterial.normal.intensity = 0.18
                barrelMaterial.roughness.contents = tex.pebbleRoughness
                barrelMaterial.metalness.contents = 0.08
                barrelMaterial.clearCoat.contents = 0.04
                barrelMaterial.clearCoatRoughness.contents = 0.72
                chromeMaterial.diffuse.contents = NSColor(red: 0.84, green: 0.86, blue: 0.90, alpha: 1.0)
                chromeMaterial.metalness.contents = 0.96
                chromeMaterial.roughness.contents = 0.16
                tailCapMaterial.diffuse.contents = chromeMaterial.diffuse.contents
                tailCapMaterial.metalness.contents = 0.96
                tailCapMaterial.roughness.contents = 0.16
                tailInsertMaterial.diffuse.contents = NSColor(red: 0.09, green: 0.095, blue: 0.105, alpha: 1.0)
                tailInsertMaterial.metalness.contents = 0.06
                tailInsertMaterial.roughness.contents = 0.46
                nibMaterial.diffuse.contents = NSColor(red: 0.09, green: 0.095, blue: 0.105, alpha: 1.0)
                nibMaterial.metalness.contents = 0.06
                nibMaterial.roughness.contents = 0.46
                setStrip(
                    top: NSColor(red: 0.16, green: 0.165, blue: 0.175, alpha: 1.0),
                    mid: NSColor(red: 0.12, green: 0.125, blue: 0.135, alpha: 1.0),
                    bot: NSColor(red: 0.095, green: 0.098, blue: 0.108, alpha: 1.0),
                    rough: 0.42, metal: 0.12,
                    wordColor: NSColor(white: 0.56, alpha: 0.64),
                    useSharedOppo: true
                )

            case .pearlWhite:
                barrelMaterial.diffuse.contents = NSColor(red: 0.935, green: 0.94, blue: 0.95, alpha: 1.0)
                barrelMaterial.normal.intensity = 0.05
                barrelMaterial.roughness.contents = 0.28
                barrelMaterial.metalness.contents = 0.03
                barrelMaterial.clearCoat.contents = 0.14
                barrelMaterial.clearCoatRoughness.contents = 0.48
                chromeMaterial.diffuse.contents = NSColor(red: 0.89, green: 0.90, blue: 0.92, alpha: 1.0)
                chromeMaterial.metalness.contents = 0.92
                chromeMaterial.roughness.contents = 0.18
                tailCapMaterial.diffuse.contents = chromeMaterial.diffuse.contents
                tailCapMaterial.metalness.contents = 0.92
                tailCapMaterial.roughness.contents = 0.18
                tailInsertMaterial.diffuse.contents = NSColor(red: 0.85, green: 0.86, blue: 0.88, alpha: 1.0)
                tailInsertMaterial.metalness.contents = 0.04
                tailInsertMaterial.roughness.contents = 0.36
                nibMaterial.diffuse.contents = NSColor(red: 0.90, green: 0.905, blue: 0.92, alpha: 1.0)
                nibMaterial.metalness.contents = 0.02
                nibMaterial.roughness.contents = 0.36
                setStrip(
                    top: NSColor(red: 0.96, green: 0.965, blue: 0.975, alpha: 1.0),
                    mid: NSColor(red: 0.915, green: 0.92, blue: 0.932, alpha: 1.0),
                    bot: NSColor(red: 0.86, green: 0.865, blue: 0.88, alpha: 1.0),
                    rough: 0.26, metal: 0.04,
                    wordColor: NSColor(white: 0.42, alpha: 0.62)
                )

            case .spaceSilver:
                barrelMaterial.diffuse.contents = NSColor(red: 0.72, green: 0.74, blue: 0.78, alpha: 1.0)
                barrelMaterial.normal.intensity = 0.08
                barrelMaterial.roughness.contents = 0.34
                barrelMaterial.metalness.contents = 0.72
                barrelMaterial.clearCoat.contents = 0.08
                barrelMaterial.clearCoatRoughness.contents = 0.50
                chromeMaterial.diffuse.contents = NSColor(red: 0.86, green: 0.88, blue: 0.92, alpha: 1.0)
                chromeMaterial.metalness.contents = 0.98
                chromeMaterial.roughness.contents = 0.14
                tailCapMaterial.diffuse.contents = chromeMaterial.diffuse.contents
                tailCapMaterial.metalness.contents = 0.98
                tailCapMaterial.roughness.contents = 0.14
                tailInsertMaterial.diffuse.contents = NSColor(red: 0.20, green: 0.21, blue: 0.23, alpha: 1.0)
                tailInsertMaterial.metalness.contents = 0.10
                tailInsertMaterial.roughness.contents = 0.42
                nibMaterial.diffuse.contents = NSColor(red: 0.20, green: 0.21, blue: 0.23, alpha: 1.0)
                nibMaterial.metalness.contents = 0.10
                nibMaterial.roughness.contents = 0.42
                setStrip(
                    top: NSColor(red: 0.78, green: 0.80, blue: 0.84, alpha: 1.0),
                    mid: NSColor(red: 0.68, green: 0.70, blue: 0.74, alpha: 1.0),
                    bot: NSColor(red: 0.60, green: 0.62, blue: 0.66, alpha: 1.0),
                    rough: 0.30, metal: 0.65,
                    wordColor: NSColor(white: 0.20, alpha: 0.64)
                )
            }
        }

        xiaomiButtonsNode?.isHidden = !(model == .xiaomiFocusPenWhite || model == .xiaomiFocusPenBlack)

        func applyXiaomiFocusBlackStyle() {
            barrelMaterial.diffuse.contents = NSColor(red: 0.105, green: 0.108, blue: 0.118, alpha: 1.0)
            barrelMaterial.normal.intensity = 0.04
            barrelMaterial.roughness.contents = 0.48
            barrelMaterial.metalness.contents = 0.08
            barrelMaterial.clearCoat.contents = 0.05
            barrelMaterial.clearCoatRoughness.contents = 0.64
            chromeMaterial.diffuse.contents = NSColor(red: 0.82, green: 0.71, blue: 0.49, alpha: 1.0)
            chromeMaterial.metalness.contents = 0.95
            chromeMaterial.roughness.contents = 0.20
            tailCapMaterial.diffuse.contents = NSColor(red: 0.80, green: 0.69, blue: 0.48, alpha: 1.0)
            tailCapMaterial.metalness.contents = 0.95
            tailCapMaterial.roughness.contents = 0.20
            tailInsertMaterial.diffuse.contents = NSColor(red: 0.08, green: 0.082, blue: 0.09, alpha: 1.0)
            tailInsertMaterial.metalness.contents = 0.06
            tailInsertMaterial.roughness.contents = 0.46
            nibMaterial.diffuse.contents = NSColor(red: 0.075, green: 0.078, blue: 0.085, alpha: 1.0)
            nibMaterial.metalness.contents = 0.05
            nibMaterial.roughness.contents = 0.45
            xiaomiButtonMaterial.diffuse.contents = NSColor(red: 0.165, green: 0.17, blue: 0.185, alpha: 1.0)
            xiaomiButtonMaterial.metalness.contents = 0.12
            xiaomiButtonMaterial.roughness.contents = 0.40
            setStrip(
                top: NSColor(red: 0.165, green: 0.17, blue: 0.182, alpha: 1.0),
                mid: NSColor(red: 0.12, green: 0.124, blue: 0.135, alpha: 1.0),
                bot: NSColor(red: 0.088, green: 0.092, blue: 0.10, alpha: 1.0),
                rough: 0.40, metal: 0.10,
                wordColor: NSColor(red: 0.82, green: 0.72, blue: 0.52, alpha: 0.78)
            )
        }

        switch model {
        case .xiaomiFocusPenWhite:
            switch colorPreset {
            case .graphite:
                applyXiaomiFocusBlackStyle()
            case .spaceSilver:
                // Titanium Silver & Champagne Gold accent Focus Pen
                barrelMaterial.diffuse.contents = NSColor(red: 0.75, green: 0.77, blue: 0.81, alpha: 1.0)
                barrelMaterial.normal.intensity = 0.05
                barrelMaterial.roughness.contents = 0.30
                barrelMaterial.metalness.contents = 0.68
                barrelMaterial.clearCoat.contents = 0.10
                barrelMaterial.clearCoatRoughness.contents = 0.46
                chromeMaterial.diffuse.contents = NSColor(red: 0.84, green: 0.74, blue: 0.54, alpha: 1.0)
                chromeMaterial.metalness.contents = 0.95
                chromeMaterial.roughness.contents = 0.18
                tailCapMaterial.diffuse.contents = chromeMaterial.diffuse.contents
                tailCapMaterial.metalness.contents = 0.95
                tailCapMaterial.roughness.contents = 0.18
                tailInsertMaterial.diffuse.contents = NSColor(red: 0.62, green: 0.64, blue: 0.68, alpha: 1.0)
                tailInsertMaterial.metalness.contents = 0.25
                tailInsertMaterial.roughness.contents = 0.38
                nibMaterial.diffuse.contents = NSColor(red: 0.22, green: 0.23, blue: 0.25, alpha: 1.0)
                nibMaterial.metalness.contents = 0.08
                nibMaterial.roughness.contents = 0.42
                xiaomiButtonMaterial.diffuse.contents = NSColor(red: 0.70, green: 0.72, blue: 0.76, alpha: 1.0)
                xiaomiButtonMaterial.metalness.contents = 0.55
                xiaomiButtonMaterial.roughness.contents = 0.30
                setStrip(
                    top: NSColor(red: 0.80, green: 0.82, blue: 0.86, alpha: 1.0),
                    mid: NSColor(red: 0.71, green: 0.73, blue: 0.77, alpha: 1.0),
                    bot: NSColor(red: 0.63, green: 0.65, blue: 0.69, alpha: 1.0),
                    rough: 0.28, metal: 0.58,
                    wordColor: NSColor(white: 0.22, alpha: 0.68)
                )
            case .pearlWhite:
                // Xiaomi Focus Pen (White & Champagne Gold): satin ceramic pearl-white body,
                // signature champagne-gold anodized tail & nib accent rings, subtle `xiaomi` wordmark
                barrelMaterial.diffuse.contents = NSColor(red: 0.945, green: 0.948, blue: 0.952, alpha: 1.0)
                barrelMaterial.normal.intensity = 0.025
                barrelMaterial.roughness.contents = 0.28
                barrelMaterial.metalness.contents = 0.02
                barrelMaterial.clearCoat.contents = 0.14
                barrelMaterial.clearCoatRoughness.contents = 0.44
                chromeMaterial.diffuse.contents = NSColor(red: 0.84, green: 0.74, blue: 0.54, alpha: 1.0)
                chromeMaterial.metalness.contents = 0.94
                chromeMaterial.roughness.contents = 0.20
                tailCapMaterial.diffuse.contents = NSColor(red: 0.85, green: 0.75, blue: 0.55, alpha: 1.0)
                tailCapMaterial.metalness.contents = 0.94
                tailCapMaterial.roughness.contents = 0.20
                tailInsertMaterial.diffuse.contents = NSColor(red: 0.91, green: 0.912, blue: 0.92, alpha: 1.0)
                tailInsertMaterial.metalness.contents = 0.03
                tailInsertMaterial.roughness.contents = 0.36
                nibMaterial.diffuse.contents = NSColor(red: 0.89, green: 0.895, blue: 0.905, alpha: 1.0)
                nibMaterial.metalness.contents = 0.02
                nibMaterial.roughness.contents = 0.38
                xiaomiButtonMaterial.diffuse.contents = NSColor(red: 0.925, green: 0.928, blue: 0.935, alpha: 1.0)
                xiaomiButtonMaterial.metalness.contents = 0.04
                xiaomiButtonMaterial.roughness.contents = 0.32
                setStrip(
                    top: NSColor(red: 0.97, green: 0.972, blue: 0.978, alpha: 1.0),
                    mid: NSColor(red: 0.925, green: 0.928, blue: 0.935, alpha: 1.0),
                    bot: NSColor(red: 0.875, green: 0.88, blue: 0.888, alpha: 1.0),
                    rough: 0.26, metal: 0.02,
                    wordColor: NSColor(red: 0.56, green: 0.48, blue: 0.34, alpha: 0.74)
                )
            }

        case .xiaomiFocusPenBlack:
            applyXiaomiFocusBlackStyle()

        case .xiaomiSmartPen2:
            // Xiaomi Smart Pen (2nd Gen): crisp alabaster matte white + brushed silver rings
            barrelMaterial.diffuse.contents = NSColor(red: 0.95, green: 0.955, blue: 0.962, alpha: 1.0)
            barrelMaterial.normal.intensity = 0.015
            barrelMaterial.roughness.contents = 0.24
            barrelMaterial.metalness.contents = 0.02
            barrelMaterial.clearCoat.contents = 0.16
            barrelMaterial.clearCoatRoughness.contents = 0.42
            chromeMaterial.diffuse.contents = NSColor(red: 0.86, green: 0.875, blue: 0.90, alpha: 1.0)
            chromeMaterial.metalness.contents = 0.90
            chromeMaterial.roughness.contents = 0.20
            tailCapMaterial.diffuse.contents = NSColor(red: 0.94, green: 0.945, blue: 0.955, alpha: 1.0)
            tailCapMaterial.metalness.contents = 0.03
            tailCapMaterial.roughness.contents = 0.26
            tailInsertMaterial.diffuse.contents = NSColor(red: 0.90, green: 0.905, blue: 0.915, alpha: 1.0)
            tailInsertMaterial.metalness.contents = 0.02
            tailInsertMaterial.roughness.contents = 0.30
            nibMaterial.diffuse.contents = NSColor(red: 0.92, green: 0.925, blue: 0.935, alpha: 1.0)
            nibMaterial.metalness.contents = 0.01
            nibMaterial.roughness.contents = 0.32
            setStrip(
                top: NSColor(red: 0.975, green: 0.978, blue: 0.985, alpha: 1.0),
                mid: NSColor(red: 0.932, green: 0.936, blue: 0.945, alpha: 1.0),
                bot: NSColor(red: 0.88, green: 0.886, blue: 0.898, alpha: 1.0),
                rough: 0.24, metal: 0.02,
                wordColor: NSColor(white: 0.46, alpha: 0.62)
            )

        case .oppoPencil2Pro:
            applyOppo2ProColorOverride(colorPreset)

        case .oppoPencil2White:
            // Smooth matte pearl-white body, brushed silver tail/seam, light warm-grey soft nib
            barrelMaterial.diffuse.contents = NSColor(red: 0.925, green: 0.93, blue: 0.94, alpha: 1.0)
            barrelMaterial.normal.intensity = 0.03
            barrelMaterial.roughness.contents = 0.32
            barrelMaterial.metalness.contents = 0.03
            barrelMaterial.clearCoat.contents = 0.08
            barrelMaterial.clearCoatRoughness.contents = 0.60
            chromeMaterial.diffuse.contents = NSColor(red: 0.84, green: 0.86, blue: 0.89, alpha: 1.0)
            chromeMaterial.metalness.contents = 0.90
            chromeMaterial.roughness.contents = 0.22
            tailCapMaterial.diffuse.contents = NSColor(red: 0.86, green: 0.87, blue: 0.90, alpha: 1.0)
            tailCapMaterial.metalness.contents = 0.85
            tailCapMaterial.roughness.contents = 0.24
            tailInsertMaterial.diffuse.contents = NSColor(red: 0.82, green: 0.83, blue: 0.85, alpha: 1.0)
            tailInsertMaterial.metalness.contents = 0.04
            tailInsertMaterial.roughness.contents = 0.42
            nibMaterial.diffuse.contents = NSColor(red: 0.80, green: 0.81, blue: 0.83, alpha: 1.0)
            nibMaterial.metalness.contents = 0.02
            nibMaterial.roughness.contents = 0.44
            setStrip(
                top: NSColor(red: 0.955, green: 0.96, blue: 0.97, alpha: 1.0),
                mid: NSColor(red: 0.905, green: 0.91, blue: 0.922, alpha: 1.0),
                bot: NSColor(red: 0.85, green: 0.855, blue: 0.87, alpha: 1.0),
                rough: 0.30, metal: 0.03,
                wordColor: NSColor(white: 0.42, alpha: 0.68)
            )

        case .oppoPencil2Black:
            // Smooth matte charcoal-black (no leather pebble grain), gunmetal rings, black nib
            barrelMaterial.diffuse.contents = NSColor(red: 0.11, green: 0.115, blue: 0.125, alpha: 1.0)
            barrelMaterial.normal.intensity = 0.025
            barrelMaterial.roughness.contents = 0.56
            barrelMaterial.metalness.contents = 0.08
            barrelMaterial.clearCoat.contents = 0.03
            barrelMaterial.clearCoatRoughness.contents = 0.72
            chromeMaterial.diffuse.contents = NSColor(red: 0.46, green: 0.48, blue: 0.52, alpha: 1.0)
            chromeMaterial.metalness.contents = 0.90
            chromeMaterial.roughness.contents = 0.24
            tailCapMaterial.diffuse.contents = NSColor(red: 0.38, green: 0.40, blue: 0.44, alpha: 1.0)
            tailCapMaterial.metalness.contents = 0.88
            tailCapMaterial.roughness.contents = 0.26
            tailInsertMaterial.diffuse.contents = NSColor(red: 0.08, green: 0.085, blue: 0.095, alpha: 1.0)
            tailInsertMaterial.metalness.contents = 0.05
            tailInsertMaterial.roughness.contents = 0.50
            nibMaterial.diffuse.contents = NSColor(red: 0.075, green: 0.08, blue: 0.088, alpha: 1.0)
            nibMaterial.metalness.contents = 0.05
            nibMaterial.roughness.contents = 0.48
            setStrip(
                top: NSColor(red: 0.18, green: 0.185, blue: 0.20, alpha: 1.0),
                mid: NSColor(red: 0.13, green: 0.135, blue: 0.145, alpha: 1.0),
                bot: NSColor(red: 0.095, green: 0.10, blue: 0.11, alpha: 1.0),
                rough: 0.44, metal: 0.10,
                wordColor: NSColor(white: 0.62, alpha: 0.66)
            )

        case .oppoPencil2R:
            // Signature dual-tone: bright clean white body + flush white tail cap + matte BLACK nib
            barrelMaterial.diffuse.contents = NSColor(red: 0.95, green: 0.955, blue: 0.962, alpha: 1.0)
            barrelMaterial.normal.intensity = 0.015
            barrelMaterial.roughness.contents = 0.26
            barrelMaterial.metalness.contents = 0.02
            barrelMaterial.clearCoat.contents = 0.14
            barrelMaterial.clearCoatRoughness.contents = 0.46
            chromeMaterial.diffuse.contents = NSColor(red: 0.86, green: 0.87, blue: 0.89, alpha: 1.0)
            chromeMaterial.metalness.contents = 0.80
            chromeMaterial.roughness.contents = 0.24
            tailCapMaterial.diffuse.contents = NSColor(red: 0.94, green: 0.945, blue: 0.955, alpha: 1.0)
            tailCapMaterial.metalness.contents = 0.02
            tailCapMaterial.roughness.contents = 0.28
            tailInsertMaterial.diffuse.contents = NSColor(red: 0.88, green: 0.885, blue: 0.90, alpha: 1.0)
            tailInsertMaterial.metalness.contents = 0.02
            tailInsertMaterial.roughness.contents = 0.34
            nibMaterial.diffuse.contents = NSColor(red: 0.08, green: 0.085, blue: 0.095, alpha: 1.0)
            nibMaterial.metalness.contents = 0.05
            nibMaterial.roughness.contents = 0.46
            setStrip(
                top: NSColor(red: 0.97, green: 0.975, blue: 0.98, alpha: 1.0),
                mid: NSColor(red: 0.925, green: 0.93, blue: 0.94, alpha: 1.0),
                bot: NSColor(red: 0.87, green: 0.878, blue: 0.89, alpha: 1.0),
                rough: 0.26, metal: 0.02,
                wordColor: NSColor(white: 0.46, alpha: 0.60)
            )

        case .onePlusStylo2:
            // OnePlus Stylo 2 / 2 Pro: obsidian slate micro-pebble grain + gunmetal tail + `OnePlus` wordmark
            barrelMaterial.diffuse.contents = tex.pebbleAlbedo
            barrelMaterial.normal.intensity = 0.20
            barrelMaterial.roughness.contents = tex.pebbleRoughness
            barrelMaterial.metalness.contents = 0.12
            barrelMaterial.clearCoat.contents = 0.04
            barrelMaterial.clearCoatRoughness.contents = 0.68
            chromeMaterial.diffuse.contents = NSColor(red: 0.62, green: 0.65, blue: 0.70, alpha: 1.0)
            chromeMaterial.metalness.contents = 0.94
            chromeMaterial.roughness.contents = 0.20
            tailCapMaterial.diffuse.contents = NSColor(red: 0.56, green: 0.59, blue: 0.64, alpha: 1.0)
            tailCapMaterial.metalness.contents = 0.95
            tailCapMaterial.roughness.contents = 0.19
            tailInsertMaterial.diffuse.contents = NSColor(red: 0.08, green: 0.085, blue: 0.095, alpha: 1.0)
            tailInsertMaterial.metalness.contents = 0.08
            tailInsertMaterial.roughness.contents = 0.46
            nibMaterial.diffuse.contents = NSColor(red: 0.085, green: 0.09, blue: 0.10, alpha: 1.0)
            nibMaterial.metalness.contents = 0.06
            nibMaterial.roughness.contents = 0.44
            setStrip(
                top: NSColor(red: 0.175, green: 0.18, blue: 0.195, alpha: 1.0),
                mid: NSColor(red: 0.125, green: 0.13, blue: 0.145, alpha: 1.0),
                bot: NSColor(red: 0.09, green: 0.095, blue: 0.108, alpha: 1.0),
                rough: 0.38, metal: 0.14,
                wordColor: NSColor(white: 0.66, alpha: 0.70)
            )

        case .onePlusStylo2White:
            // OnePlus Stylo 2 White: satin frost-white + crisp silver tail + `OnePlus` wordmark
            barrelMaterial.diffuse.contents = NSColor(red: 0.935, green: 0.942, blue: 0.955, alpha: 1.0)
            barrelMaterial.normal.intensity = 0.04
            barrelMaterial.roughness.contents = 0.28
            barrelMaterial.metalness.contents = 0.04
            barrelMaterial.clearCoat.contents = 0.12
            barrelMaterial.clearCoatRoughness.contents = 0.50
            chromeMaterial.diffuse.contents = NSColor(red: 0.85, green: 0.87, blue: 0.90, alpha: 1.0)
            chromeMaterial.metalness.contents = 0.94
            chromeMaterial.roughness.contents = 0.18
            tailCapMaterial.diffuse.contents = NSColor(red: 0.82, green: 0.84, blue: 0.88, alpha: 1.0)
            tailCapMaterial.metalness.contents = 0.94
            tailCapMaterial.roughness.contents = 0.18
            tailInsertMaterial.diffuse.contents = NSColor(red: 0.76, green: 0.78, blue: 0.81, alpha: 1.0)
            tailInsertMaterial.metalness.contents = 0.08
            tailInsertMaterial.roughness.contents = 0.36
            nibMaterial.diffuse.contents = NSColor(red: 0.82, green: 0.835, blue: 0.86, alpha: 1.0)
            nibMaterial.metalness.contents = 0.03
            nibMaterial.roughness.contents = 0.40
            setStrip(
                top: NSColor(red: 0.965, green: 0.97, blue: 0.98, alpha: 1.0),
                mid: NSColor(red: 0.915, green: 0.922, blue: 0.936, alpha: 1.0),
                bot: NSColor(red: 0.86, green: 0.87, blue: 0.886, alpha: 1.0),
                rough: 0.26, metal: 0.04,
                wordColor: NSColor(white: 0.34, alpha: 0.68)
            )

        case .oppoPencil3:
            // OPPO Pencil 3 / 3 Pro: ultra-minimalist alabaster white seamless body + flush tip
            barrelMaterial.diffuse.contents = NSColor(red: 0.955, green: 0.958, blue: 0.965, alpha: 1.0)
            barrelMaterial.normal.intensity = 0.01
            barrelMaterial.roughness.contents = 0.22
            barrelMaterial.metalness.contents = 0.02
            barrelMaterial.clearCoat.contents = 0.20
            barrelMaterial.clearCoatRoughness.contents = 0.38
            chromeMaterial.diffuse.contents = NSColor(red: 0.90, green: 0.91, blue: 0.93, alpha: 1.0)
            chromeMaterial.metalness.contents = 0.82
            chromeMaterial.roughness.contents = 0.20
            tailCapMaterial.diffuse.contents = NSColor(red: 0.95, green: 0.955, blue: 0.962, alpha: 1.0)
            tailCapMaterial.metalness.contents = 0.02
            tailCapMaterial.roughness.contents = 0.24
            tailInsertMaterial.diffuse.contents = NSColor(red: 0.91, green: 0.915, blue: 0.925, alpha: 1.0)
            tailInsertMaterial.metalness.contents = 0.02
            tailInsertMaterial.roughness.contents = 0.30
            nibMaterial.diffuse.contents = NSColor(red: 0.94, green: 0.945, blue: 0.952, alpha: 1.0)
            nibMaterial.metalness.contents = 0.01
            nibMaterial.roughness.contents = 0.28
            setStrip(
                top: NSColor(red: 0.978, green: 0.98, blue: 0.986, alpha: 1.0),
                mid: NSColor(red: 0.938, green: 0.942, blue: 0.95, alpha: 1.0),
                bot: NSColor(red: 0.885, green: 0.892, blue: 0.905, alpha: 1.0),
                rough: 0.22, metal: 0.02,
                wordColor: NSColor(white: 0.50, alpha: 0.55)
            )

        case .oppoPencil1:
            // OPPO Pencil (1st Gen): glossy pearl-white smooth barrel + anodized silver-grey tail band
            barrelMaterial.diffuse.contents = NSColor(red: 0.94, green: 0.942, blue: 0.948, alpha: 1.0)
            barrelMaterial.normal.intensity = 0.0
            barrelMaterial.roughness.contents = 0.16
            barrelMaterial.metalness.contents = 0.02
            barrelMaterial.clearCoat.contents = 0.38
            barrelMaterial.clearCoatRoughness.contents = 0.24
            chromeMaterial.diffuse.contents = NSColor(red: 0.72, green: 0.74, blue: 0.77, alpha: 1.0)
            chromeMaterial.metalness.contents = 0.90
            chromeMaterial.roughness.contents = 0.22
            tailCapMaterial.diffuse.contents = NSColor(red: 0.66, green: 0.68, blue: 0.72, alpha: 1.0)
            tailCapMaterial.metalness.contents = 0.92
            tailCapMaterial.roughness.contents = 0.20
            tailInsertMaterial.diffuse.contents = NSColor(red: 0.42, green: 0.44, blue: 0.48, alpha: 1.0)
            tailInsertMaterial.metalness.contents = 0.50
            tailInsertMaterial.roughness.contents = 0.30
            nibMaterial.diffuse.contents = NSColor(red: 0.92, green: 0.925, blue: 0.935, alpha: 1.0)
            nibMaterial.metalness.contents = 0.02
            nibMaterial.roughness.contents = 0.24
            setStrip(
                top: NSColor(red: 0.97, green: 0.972, blue: 0.978, alpha: 1.0),
                mid: NSColor(red: 0.92, green: 0.925, blue: 0.934, alpha: 1.0),
                bot: NSColor(red: 0.87, green: 0.876, blue: 0.888, alpha: 1.0),
                rough: 0.18, metal: 0.02,
                wordColor: NSColor(white: 0.40, alpha: 0.62)
            )
        }
    }

    private func loadCustomModel(path: String, scaleMultiplier: Double) {
        loadedCustomModelPath = path
        loadedCustomModelScale = scaleMultiplier

        customModelNode?.removeFromParentNode()
        customModelNode = nil

        guard !path.isEmpty else {
            builtInPencilNode.isHidden = false
            return
        }

        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            fputs("[PencilBanner] 自定义 3D 模型不存在，已回退内置模型: \(path)\n", stderr)
            builtInPencilNode.isHidden = false
            return
        }

        do {
            let loadedScene = try SCNScene(url: url, options: [.checkConsistency: true])
            let rawRoot = SCNNode()
            var hasGeometry = false

            for child in loadedScene.rootNode.childNodes {
                let copy = child.clone()
                stripCamerasAndLights(from: copy)
                if containsGeometry(copy) {
                    hasGeometry = true
                    rawRoot.addChildNode(copy)
                }
            }

            guard hasGeometry else {
                fputs("[PencilBanner] 自定义 3D 模型不包含任何几何体，已回退内置模型: \(path)\n", stderr)
                builtInPencilNode.isHidden = false
                return
            }

            // Auto-align vertical or depth-oriented models horizontally along X-axis
            let (rawMin, rawMax) = rawRoot.boundingBox
            let rx = Float(rawMax.x - rawMin.x)
            let ry = Float(rawMax.y - rawMin.y)
            let rz = Float(rawMax.z - rawMin.z)
            if ry > rx && ry > rz {
                rawRoot.eulerAngles = SCNVector3(0, 0, -Float.pi / 2.0)
            } else if rz > rx && rz > ry {
                rawRoot.eulerAngles = SCNVector3(0, Float.pi / 2.0, 0)
            }

            let alignedContainer = SCNNode()
            alignedContainer.addChildNode(rawRoot)

            let (bMin, bMax) = alignedContainer.boundingBox
            let dx = Float(bMax.x - bMin.x)
            let dy = Float(bMax.y - bMin.y)
            let dz = Float(bMax.z - bMin.z)
            let longest = max(dx, max(dy, dz))
            guard longest.isFinite && longest > 0.0001 else {
                fputs("[PencilBanner] 自定义 3D 模型包围盒无效，已回退内置模型: \(path)\n", stderr)
                builtInPencilNode.isHidden = false
                return
            }

            let targetLength: Float = 6.20 * Float(scaleMultiplier)
            let scaleFactor = targetLength / longest
            let cx = Float(bMin.x + bMax.x) * 0.5
            let cy = Float(bMin.y + bMax.y) * 0.5
            let cz = Float(bMin.z + bMax.z) * 0.5

            alignedContainer.scale = SCNVector3(scaleFactor, scaleFactor, scaleFactor)
            alignedContainer.position = SCNVector3(-cx * scaleFactor, -cy * scaleFactor, -cz * scaleFactor)

            builtInPencilNode.isHidden = true
            pencilPivot.addChildNode(alignedContainer)
            customModelNode = alignedContainer
        } catch {
            fputs("[PencilBanner] 自定义 3D 模型加载失败(\(error.localizedDescription))，已回退内置模型: \(path)\n", stderr)
            builtInPencilNode.isHidden = false
        }
    }

    private func stripCamerasAndLights(from node: SCNNode) {
        node.camera = nil
        node.light = nil
        for child in node.childNodes {
            stripCamerasAndLights(from: child)
        }
    }

    private func containsGeometry(_ node: SCNNode) -> Bool {
        if node.geometry != nil { return true }
        return node.childNodes.contains { containsGeometry($0) }
    }

    func playAttachAnimation(reduceMotion: Bool) {
        updateAppearanceShadow()
        cancelWobbleSequence()

        if reduceMotion {
            posX.snap(to: 0); posY.snap(to: 0); posZ.snap(to: 0)
            rotX.snap(to: 0); rotY.snap(to: 0); rotZ.snap(to: 0)
            uniScale.snap(to: 1)
            applySpringStateToPivot()
            stopSpringLoop()
            return
        }

        // Apple Pencil Pro signature entrance driven by Wave retargetable springs:
        // If interrupted mid-flight (rapid re-attach/detach), keep live position & angular velocity!
        let invSpeed = 1.0 / motionSpeed
        let posSpring = WaveSpring(dampingRatio: 0.86, response: 0.56 * invSpeed)
        let spinSpring = WaveSpring(dampingRatio: 0.80, response: 0.78 * invSpeed)
        let scaleSpring = WaveSpring(dampingRatio: 0.84, response: 0.48 * invSpeed)

        if !isActiveAnimating {
            posX.snap(to: -0.34)
            posY.snap(to: 0.03)
            posZ.snap(to: -0.32)
            // Start slightly over one full axial revolution so the flat face sweeps past the studio light
            let startAngle: CGFloat = enableSpin ? (-.pi * 2.0 * spinTurns) : 0.0
            rotX.snap(to: startAngle)
            rotY.snap(to: -0.085)
            rotZ.snap(to: 0.016)
            uniScale.snap(to: 0.92)
            applySpringStateToPivot()
            rotX.retarget(to: 0, spring: spinSpring, velocityImpulse: enableSpin ? (6.0 * motionSpeed) : 0.0)
        } else {
            // Mid-flight re-entry: add a lively axial spin impulse toward the next forward rest turn when already near rest
            let twoPi = CGFloat.pi * 2.0
            let nearestRest = (rotX.value / twoPi).rounded() * twoPi
            if enableSpin {
                let spinDir: CGFloat = rotX.velocity >= 0 ? 1.0 : -1.0
                let nextTarget = abs(rotX.value - nearestRest) < 0.25 ? (nearestRest + spinDir * twoPi) : nearestRest
                rotX.retarget(to: nextTarget, spring: spinSpring, velocityImpulse: spinDir * (rotX.velocity >= 0 ? 5.2 : 3.2) * motionSpeed)
            } else {
                rotX.retarget(to: nearestRest, spring: spinSpring)
            }
        }

        posX.retarget(to: 0, spring: posSpring)
        posY.retarget(to: 0, spring: posSpring)
        posZ.retarget(to: 0, spring: posSpring)
        rotY.retarget(to: 0, spring: posSpring)
        rotZ.retarget(to: 0, spring: WaveSpring(dampingRatio: 0.80, response: 0.46 * invSpeed))
        uniScale.retarget(to: 1.0, spring: scaleSpring)

        startSpringLoop()
    }

    func playMislocatedTilt(reduceMotion: Bool) {
        guard !reduceMotion else { return }
        cancelWobbleSequence()

        let wobbleSpring = WaveSpring(dampingRatio: 0.56, response: 0.26)
        let settleSpring = WaveSpring(dampingRatio: 0.78, response: 0.40)

        let steps: [(delay: TimeInterval, rx: CGFloat, rz: CGFloat, spring: WaveSpring)] = [
            (0.16,  0.14, -0.042, wobbleSpring),
            (0.28, -0.10,  0.035, wobbleSpring),
            (0.40,  0.06, -0.018, wobbleSpring),
            (0.52,  0.00,  0.000, settleSpring)
        ]

        for step in steps {
            var item: DispatchWorkItem!
            item = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                let twoPi = CGFloat.pi * 2.0
                let base = (self.rotX.target / twoPi).rounded() * twoPi
                self.rotX.retarget(to: base + step.rx, spring: step.spring)
                self.rotZ.retarget(to: step.rz, spring: step.spring)
                self.pendingWobbleTimers.removeAll { $0 === item }
                self.startSpringLoop()
            }
            pendingWobbleTimers.append(item)
            DispatchQueue.main.asyncAfter(deadline: .now() + step.delay, execute: item)
        }
    }

    func playDismissAnimation(reduceMotion: Bool) {
        cancelWobbleSequence()
        if reduceMotion {
            stopSpringLoop()
            return
        }

        // Retarget smoothly with current momentum; tuned to finish right alongside the 0.22s capsule retract
        let retractSpring = WaveSpring(dampingRatio: 0.94, response: 0.22 / motionSpeed)
        posY.retarget(to: 0.085, spring: retractSpring)
        posZ.retarget(to: -0.18, spring: retractSpring)
        let twoPi = CGFloat.pi * 2.0
        let base = (rotX.value / twoPi).rounded() * twoPi
        rotX.retarget(to: base - 0.24, spring: retractSpring)
        uniScale.retarget(to: 0.94, spring: retractSpring)
        startSpringLoop()
    }

    func setPreviewSpinAngleDegrees(_ degrees: CGFloat) {
        cancelWobbleSequence()
        stopSpringLoop()
        let rad = degrees * .pi / 180.0
        posX.snap(to: 0); posY.snap(to: 0); posZ.snap(to: 0)
        rotX.snap(to: rad); rotY.snap(to: 0); rotZ.snap(to: 0)
        uniScale.snap(to: 1)
        applySpringStateToPivot()
    }

    /// Synchronous offscreen snapshot helper for `--render-preview`.
    func renderSnapshotImage(size: CGSize) -> NSImage? {
        let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
        renderer.scene = scene
        renderer.pointOfView = cameraNode
        return renderer.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X)
    }

    /// Exports a tightly cropped, pure transparent RGBA PNG of the given built-in stylus model
    /// strictly following `docs/AI_STYLUS_PROMPT.md` (horizontal, tip-right, alpha=0 bg, zero shadow).
    func exportTransparentStylusPNG(model: StylusModelPreset, to outputPath: String, canvasWidth: Int = 2400) -> Bool {
        applyBuiltInStyle(model: model, colorPreset: model.defaultColorPreset, wordmark: "")
        builtInPencilNode.isHidden = false
        customModelNode?.isHidden = true

        let prevFloorHidden = shadowFloorNode.isHidden
        let prevEnvIntensity = scene.lightingEnvironment.intensity
        let prevKey = keyLightNode.light?.intensity ?? 0
        let prevTop = topStripLightNode.light?.intensity ?? 0
        let prevFill = fillLightNode.light?.intensity ?? 0
        let prevRim = rimLightNode.light?.intensity ?? 0

        // Neutral studio lighting matching `oppo_pencil_2_pro.png` on pure transparent background
        let isLightBody = (model.defaultColorPreset == .pearlWhite)
        shadowFloorNode.isHidden = true
        scene.background.contents = NSColor.clear
        scene.lightingEnvironment.intensity = isLightBody ? 0.68 : 1.08
        keyLightNode.light?.intensity = isLightBody ? 460 : 960
        topStripLightNode.light?.intensity = isLightBody ? 320 : 780
        fillLightNode.light?.intensity = isLightBody ? 240 : 380
        rimLightNode.light?.intensity = isLightBody ? 180 : 520
        rimLightNode.light?.color = NSColor(white: 1.0, alpha: 1.0)
        setPreviewSpinAngleDegrees(0)

        let ssWidth = canvasWidth * 2
        let ssHeight = Int((Double(ssWidth) * (38.0 / 250.0)).rounded())
        let size = CGSize(width: ssWidth, height: ssHeight)
        let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
        renderer.scene = scene
        renderer.pointOfView = cameraNode
        // Supersample 2x with .none + high-quality CoreGraphics downsample to get razor-sharp AA & zero color fringe
        let rendered = renderer.snapshot(atTime: 0, with: size, antialiasingMode: .none)

        // Restore state
        shadowFloorNode.isHidden = prevFloorHidden
        scene.lightingEnvironment.intensity = prevEnvIntensity
        keyLightNode.light?.intensity = prevKey
        topStripLightNode.light?.intensity = prevTop
        fillLightNode.light?.intensity = prevFill
        rimLightNode.light?.intensity = prevRim

        guard let cgImg = rendered.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return false
        }

        let w = cgImg.width
        let h = cgImg.height
        let bytesPerRow = w * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * h)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(cgImg, in: CGRect(x: 0, y: 0, width: w, height: h))

        // Sanitize premultiplied RGBA pixels so Metal transparent edges never show color speckles
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            let row = y * bytesPerRow
            for x in 0..<w {
                let p = row + x * 4
                let a = pixels[p + 3]
                if a <= 10 {
                    pixels[p] = 0
                    pixels[p + 1] = 0
                    pixels[p + 2] = 0
                    pixels[p + 3] = 0
                } else {
                    if pixels[p] > a { pixels[p] = a }
                    if pixels[p + 1] > a { pixels[p + 1] = a }
                    if pixels[p + 2] > a { pixels[p + 2] = a }
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        guard maxX >= minX && maxY >= minY else { return false }

        let penW = maxX - minX + 1
        let penH = maxY - minY + 1
        let padX = max(12, Int((Double(penW) * 0.015).rounded()))
        let padY = max(12, Int((Double(penH) * 0.14).rounded()))
        let cropX = max(0, minX - padX)
        let cropY = max(0, minY - padY)
        let cropW = min(w - cropX, penW + padX * 2)
        let cropH = min(h - cropY, penH + padY * 2)

        guard let cleanFull = ctx.makeImage(),
              let fullCropped = cleanFull.cropping(to: CGRect(x: cropX, y: cropY, width: cropW, height: cropH)) else {
            return false
        }

        // Downsample 2x back to crisp ~2260px output width
        let outW = max(1, cropW / 2)
        let outH = max(1, cropH / 2)
        guard let outCtx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: outW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }
        outCtx.interpolationQuality = .high
        outCtx.clear(CGRect(x: 0, y: 0, width: outW, height: outH))
        outCtx.draw(fullCropped, in: CGRect(x: 0, y: 0, width: outW, height: outH))
        guard let finalImg = outCtx.makeImage() else { return false }
        let rep = NSBitmapImageRep(cgImage: finalImg)
        guard let pngData = rep.representation(using: .png, properties: [:]) else { return false }
        let outURL = URL(fileURLWithPath: outputPath)
        try? FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try pngData.write(to: outURL)
            return true
        } catch {
            return false
        }
    }
}

// MARK: - Procedural PBR Texture Generator

private struct ProceduralTextures {
    let pebbleAlbedo: CGImage
    let pebbleNormal: CGImage
    let pebbleRoughness: CGImage
    let flatFaceAlbedo: CGImage
    let studioEnv: CGImage
    let contactShadow: CGImage

    static func generate() -> ProceduralTextures {
        let (albedo, normal, rough) = makePebbleMaps(size: 256)
        return ProceduralTextures(
            pebbleAlbedo: albedo,
            pebbleNormal: normal,
            pebbleRoughness: rough,
            flatFaceAlbedo: makeFlatFaceTexture(width: 2048, height: 40),
            studioEnv: makeStudioEnvironment(width: 512, height: 256),
            contactShadow: makeContactShadow(width: 512, height: 128)
        )
    }

    private static func makePebbleMaps(size: Int) -> (CGImage, CGImage, CGImage) {
        var height = [Float](repeating: 0, count: size * size)
        var seed: UInt64 = 0x123456789ABCDEF0
        @inline(__always) func nextRand() -> Float {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Float((seed >> 40) & 0xFFFFFF) / Float(0xFFFFFF)
        }

        // Ultra-fine micro-pebble grain matching OPPO Pencil 2 Pro's subtle matte barrel
        let cellCount = 920
        var ptsX = [Float](repeating: 0, count: cellCount)
        var ptsY = [Float](repeating: 0, count: cellCount)
        for i in 0..<cellCount {
            ptsX[i] = nextRand()
            ptsY[i] = nextRand()
        }

        for y in 0..<size {
            let fy = Float(y) / Float(size)
            for x in 0..<size {
                let fx = Float(x) / Float(size)
                var d1: Float = 10.0
                for i in 0..<cellCount {
                    var dx = abs(fx - ptsX[i])
                    if dx > 0.5 { dx = 1.0 - dx }
                    var dy = abs(fy - ptsY[i])
                    if dy > 0.5 { dy = 1.0 - dy }
                    let d = dx * dx + dy * dy
                    if d < d1 { d1 = d }
                }
                let dome = max(0.0, 1.0 - sqrt(d1) * 34.0)
                let fine = (nextRand() - 0.5) * 0.05
                height[y * size + x] = min(1.0, max(0.0, dome * 0.72 + 0.14 + fine))
            }
        }

        var albedoBytes = [UInt8](repeating: 255, count: size * size * 4)
        var normalBytes = [UInt8](repeating: 255, count: size * size * 4)
        var roughBytes = [UInt8](repeating: 255, count: size * size * 4)

        for y in 0..<size {
            let ym = (y - 1 + size) % size
            let yp = (y + 1) % size
            for x in 0..<size {
                let xm = (x - 1 + size) % size
                let xp = (x + 1) % size
                let idx = y * size + x
                let h = height[idx]

                // Deep velvety matte graphite albedo
                let baseVal = UInt8(min(255, max(0, Int(19 + h * 9))))
                let p = idx * 4
                albedoBytes[p] = baseVal
                albedoBytes[p + 1] = baseVal
                albedoBytes[p + 2] = baseVal + 2
                albedoBytes[p + 3] = 255

                // Subtle tangent-space normal
                let dx = (height[y * size + xp] - height[y * size + xm]) * 0.95
                let dy = (height[yp * size + x] - height[ym * size + x]) * 0.95
                let invLen = 1.0 / sqrt(dx * dx + dy * dy + 1.0)
                normalBytes[p] = UInt8(min(255, max(0, Int((-dx * invLen * 0.5 + 0.5) * 255))))
                normalBytes[p + 1] = UInt8(min(255, max(0, Int((-dy * invLen * 0.5 + 0.5) * 255))))
                normalBytes[p + 2] = UInt8(min(255, max(0, Int((invLen * 0.5 + 0.5) * 255))))
                normalBytes[p + 3] = 255

                // Velvet-matte roughness (keeps highlights soft & natural)
                let rVal = UInt8(min(255, max(0, Int(196 - h * 20))))
                roughBytes[p] = rVal
                roughBytes[p + 1] = rVal
                roughBytes[p + 2] = rVal
                roughBytes[p + 3] = 255
            }
        }

        return (
            makeCGImage(bytes: albedoBytes, width: size, height: size),
            makeCGImage(bytes: normalBytes, width: size, height: size),
            makeCGImage(bytes: roughBytes, width: size, height: size)
        )
    }

    static func makeFlatFaceTexture(
        width: Int,
        height: Int,
        topColor: NSColor = NSColor(red: 0.16, green: 0.165, blue: 0.175, alpha: 1.0),
        midColor: NSColor = NSColor(red: 0.12, green: 0.125, blue: 0.135, alpha: 1.0),
        botColor: NSColor = NSColor(red: 0.095, green: 0.098, blue: 0.108, alpha: 1.0),
        wordmark: String = "oppo",
        wordColor: NSColor = NSColor(white: 0.56, alpha: 0.64)
    ) -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!

        // Subtle satin vertical gradient along flat magnetic surface
        let grad = CGGradient(
            colorsSpace: colorSpace,
            colors: [topColor.cgColor, midColor.cgColor, botColor.cgColor] as CFArray,
            locations: [0.0, 0.5, 1.0]
        )!
        ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: height), end: CGPoint(x: 0, y: 0), options: [])

        // Draw crisp upright wordmark at exact 1:1 aspect ratio matching official placement (frac 0.126..0.170)
        // `flatFaceTexture` is 2048x40 (51.2:1) matching the 3D strip aspect ratio (5.530x0.108 = 51.2:1).
        if !wordmark.isEmpty {
            let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsCtx
            let fontSize: CGFloat = wordmark.count >= 6 ? 27 : 33
            let kern: CGFloat = wordmark.count >= 6 ? 0.6 : 1.6
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: fontSize, weight: wordmark.count >= 6 ? .medium : .regular),
                .foregroundColor: wordColor,
                .kern: kern
            ]
            let word = NSAttributedString(string: wordmark, attributes: attrs)
            let sz = word.size()
            let drawX = CGFloat(width) * (wordmark.count >= 6 ? 0.120 : 0.130)
            let yAdjust: CGFloat = wordmark.count >= 6 ? 1.0 : 3.0
            word.draw(at: NSPoint(x: drawX, y: (CGFloat(height) - sz.height) / 2.0 + yAdjust))
            NSGraphicsContext.restoreGraphicsState()
        }

        return ctx.makeImage()!
    }

    private static func makeStudioEnvironment(width: Int, height: Int) -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!

        // Dark neutral studio backdrop
        let bg = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                NSColor(white: 0.24, alpha: 1.0).cgColor,
                NSColor(white: 0.08, alpha: 1.0).cgColor,
                NSColor(white: 0.18, alpha: 1.0).cgColor
            ] as CFArray,
            locations: [0.0, 0.52, 1.0]
        )!
        ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: height), end: CGPoint(x: 0, y: 0), options: [])

        // Overhead main softbox strip (creates classic Apple rolling highlight along pencil barrel)
        ctx.setFillColor(NSColor(white: 1.0, alpha: 0.96).cgColor)
        ctx.fill(CGRect(x: 0, y: CGFloat(height) * 0.72, width: CGFloat(width), height: CGFloat(height) * 0.11))

        // Secondary crisp thin rim strip
        ctx.setFillColor(NSColor(red: 0.88, green: 0.93, blue: 1.0, alpha: 0.82).cgColor)
        ctx.fill(CGRect(x: 0, y: CGFloat(height) * 0.22, width: CGFloat(width), height: CGFloat(height) * 0.055))

        // Left & right accent studio cards (make chrome tail ring pop!)
        ctx.setFillColor(NSColor(white: 0.95, alpha: 0.85).cgColor)
        ctx.fill(CGRect(x: CGFloat(width) * 0.08, y: CGFloat(height) * 0.42, width: CGFloat(width) * 0.18, height: CGFloat(height) * 0.22))
        ctx.fill(CGRect(x: CGFloat(width) * 0.68, y: CGFloat(height) * 0.36, width: CGFloat(width) * 0.22, height: CGFloat(height) * 0.26))

        return ctx.makeImage()!
    }

    private static func makeContactShadow(width: Int, height: Int) -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))

        let grad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                NSColor.black.withAlphaComponent(0.70).cgColor,
                NSColor.black.withAlphaComponent(0.28).cgColor,
                NSColor.clear.cgColor
            ] as CFArray,
            locations: [0.0, 0.45, 1.0]
        )!
        ctx.saveGState()
        ctx.translateBy(x: CGFloat(width) / 2.0, y: CGFloat(height) / 2.0)
        ctx.scaleBy(x: 1.0, y: 0.24)
        ctx.drawRadialGradient(
            grad,
            startCenter: .zero, startRadius: 0,
            endCenter: .zero, endRadius: CGFloat(width) * 0.46,
            options: []
        )
        ctx.restoreGState()
        return ctx.makeImage()!
    }

    private static func makeCGImage(bytes: [UInt8], width: Int, height: Int) -> CGImage {
        var copy = bytes
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: &copy,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return ctx.makeImage()!
    }
}
