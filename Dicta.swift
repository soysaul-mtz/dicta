// Dicta — dictado por voz local para Saúl.
// ⌥Espacio graba · Whisper (whisper.cpp) transcribe en la Mac · Claude pule con el vocabulario · se pega solo.
import AppKit
import AVFoundation
import Carbon.HIToolbox
import ServiceManagement

// MARK: - Rutas y configuración

let HOME = FileManager.default.homeDirectoryForCurrentUser
let BASE: URL = {
    if let e = ProcessInfo.processInfo.environment["DICTA_HOME"] { return URL(fileURLWithPath: e) }
    return HOME.appendingPathComponent("Proyectos/dictado")
}()

struct Config: Codable {
    var atajo = "option+space"
    var idioma = "es"
    var pulir_con_claude = true
    var modelo_claude = "sonnet"
    var espera_claude_seg = 9.0
    var modelo_voz = "modelos/ggml-large-v3-turbo-q5_0.bin"
    var modelo_vad = "modelos/ggml-silero-v5.1.2.bin"
    var puerto = 8178
    var sonidos = true
    var mantener_para_hablar = true
    var pausar_reproduccion = true
    var primer_arranque_hecho = false

    static var url: URL { BASE.appendingPathComponent("config.json") }
    static func cargar() -> Config {
        guard let d = try? Data(contentsOf: url) else { let c = Config(); c.guardar(); return c }
        // Decodifica tolerando claves faltantes
        var c = Config()
        if let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            if let v = o["atajo"] as? String { c.atajo = v }
            if let v = o["idioma"] as? String { c.idioma = v }
            if let v = o["pulir_con_claude"] as? Bool { c.pulir_con_claude = v }
            if let v = o["modelo_claude"] as? String { c.modelo_claude = v }
            if let v = o["espera_claude_seg"] as? Double { c.espera_claude_seg = v }
            if let v = o["modelo_voz"] as? String { c.modelo_voz = v }
            if let v = o["modelo_vad"] as? String { c.modelo_vad = v }
            if let v = o["puerto"] as? Int { c.puerto = v }
            if let v = o["sonidos"] as? Bool { c.sonidos = v }
            if let v = o["mantener_para_hablar"] as? Bool { c.mantener_para_hablar = v }
            if let v = o["pausar_reproduccion"] as? Bool { c.pausar_reproduccion = v }
            if let v = o["primer_arranque_hecho"] as? Bool { c.primer_arranque_hecho = v }
        }
        return c
    }
    func guardar() {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let d = try? e.encode(self) { try? d.write(to: Config.url) }
    }
}

// MARK: - Registro

func anotar(_ m: String) {
    let url = BASE.appendingPathComponent("dicta.log")
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let linea = "\(f.string(from: Date()))  \(m)\n".data(using: .utf8)!
    if let tam = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, tam > 1_000_000 { try? FileManager.default.removeItem(at: url) }
    if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(linea); try? h.close() } else { try? linea.write(to: url) }
}

// MARK: - Vocabulario

struct Vocabulario {
    var terminos: [String] = []
    var lineasGlosario: [String] = []
    var forzados: [(String, String)] = []   // (variante mal oída, término correcto)

    static func cargar() -> Vocabulario {
        var v = Vocabulario()
        let txt = (try? String(contentsOf: BASE.appendingPathComponent("vocabulario.txt"), encoding: .utf8)) ?? ""
        for cruda in txt.components(separatedBy: .newlines) {
            let l = cruda.trimmingCharacters(in: .whitespaces)
            if l.isEmpty || l.hasPrefix("#") { continue }
            let partes = l.components(separatedBy: "|")
            let termino = partes[0].trimmingCharacters(in: .whitespaces)
            if termino.isEmpty { continue }
            v.terminos.append(termino)
            var variantes: [String] = []
            if partes.count > 1 {
                for x in partes[1].components(separatedBy: ",") {
                    var s = x.trimmingCharacters(in: .whitespaces)
                    if s.isEmpty { continue }
                    if s.hasPrefix("!") {
                        s.removeFirst(); s = s.trimmingCharacters(in: .whitespaces)
                        if !s.isEmpty { v.forzados.append((s, termino)) }
                    }
                    variantes.append(s)
                }
            }
            v.lineasGlosario.append(variantes.isEmpty ? termino : "\(termino) | \(variantes.joined(separator: ", "))")
        }
        // Las variantes más largas primero, para que «grock bot» gane sobre «grock»
        v.forzados.sort { $0.0.count > $1.0.count }
        return v
    }

    /// Frase corta para orientar a Whisper hacia los nombres propios.
    var pistaWhisper: String {
        "Saúl dicta notas de trabajo. Menciona: " + terminos.filter { !$0.hasPrefix("@") }.prefix(38).joined(separator: ", ") + "."
    }

    func aplicarForzados(_ texto: String) -> String {
        var t = texto
        for (mal, bien) in forzados {
            let patron = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: mal) + "(?![\\p{L}\\p{N}])"
            if let re = try? NSRegularExpression(pattern: patron, options: [.caseInsensitive]) {
                t = re.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t),
                                                withTemplate: NSRegularExpression.escapedTemplate(for: bien))
            }
        }
        return t
    }

    func promptSistema() -> String {
        let ins = (try? String(contentsOf: BASE.appendingPathComponent("instrucciones.md"), encoding: .utf8)) ?? ""
        return ins + "\n\nGLOSARIO (escritura correcta | cómo se suele oír mal):\n" + lineasGlosario.joined(separator: "\n")
    }
}

// MARK: - Texto

let ALUCINACIONES = ["subtítulos realizados por la comunidad de amara.org", "gracias por ver el video", "gracias por ver",
                     "suscríbete al canal", "suscríbete", "subtítulos por la comunidad de amara.org", "gracias", "¡gracias!"]

func limpiarSalidaWhisper(_ crudo: String, pista: String) -> String {
    var t = crudo.replacingOccurrences(of: "\n", with: " ")
    for patron in ["\\[[^\\]]*\\]", "\\([^\\)]*(música|musica|aplausos|risas|silencio)[^\\)]*\\)", "♪+"] {
        t = t.replacingOccurrences(of: patron, with: " ", options: [.regularExpression, .caseInsensitive])
    }
    t = t.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    let baja = t.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!¡"))
    if ALUCINACIONES.contains(where: { $0.trimmingCharacters(in: CharacterSet(charactersIn: " .!¡")) == baja }) { return "" }
    if t.hasPrefix(String(pista.prefix(28))) { return "" }   // Whisper repitió la pista en un silencio
    return t
}

func arreglarBasico(_ t: String) -> String {
    var s = t.trimmingCharacters(in: .whitespacesAndNewlines)
    if let p = s.first, p.isLowercase { s = p.uppercased() + s.dropFirst() }
    return s
}

func numPalabras(_ s: String) -> Int { s.split(whereSeparator: { $0 == " " || $0 == "\n" }).count }

/// ¿Claude devolvió el dictado corregido o se puso a contestar/recortar?
func salidaConfiable(entrada: String, salida: String) -> Bool {
    let a = numPalabras(entrada), b = numPalabras(salida)
    if b == 0 { return false }
    if a >= 8 && Double(b) < Double(a) * 0.45 { return false }
    if Double(b) > Double(a) * 1.6 + 12 { return false }
    return true
}

// MARK: - Grabadora

final class Grabadora {
    private var engine: AVAudioEngine?
    private var muestras: [Float] = []
    private let candado = NSLock()
    private var pico: Float = 0
    private var pisoDb: Float = -58
    private(set) var inicio = Date()

    func empezar() throws {
        let e = AVAudioEngine()
        let entrada = e.inputNode
        let fmtIn = entrada.outputFormat(forBus: 0)
        guard fmtIn.sampleRate > 0, fmtIn.channelCount > 0 else {
            throw NSError(domain: "Dicta", code: 1, userInfo: [NSLocalizedDescriptionKey: "No hay micrófono disponible"])
        }
        let fmtOut = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
        guard let conv = AVAudioConverter(from: fmtIn, to: fmtOut) else {
            throw NSError(domain: "Dicta", code: 2, userInfo: [NSLocalizedDescriptionKey: "No se pudo preparar el audio"])
        }
        candado.lock(); muestras.removeAll(keepingCapacity: true); pico = 0; pisoDb = -58; candado.unlock()
        entrada.installTap(onBus: 0, bufferSize: 1024, format: fmtIn) { [weak self] buf, _ in
            guard let self = self else { return }
            let cap = AVAudioFrameCount(Double(buf.frameLength) * 16000.0 / fmtIn.sampleRate) + 64
            guard let out = AVAudioPCMBuffer(pcmFormat: fmtOut, frameCapacity: cap) else { return }
            var dado = false
            var err: NSError?
            conv.convert(to: out, error: &err) { _, estado in
                if dado { estado.pointee = .noDataNow; return nil }
                dado = true; estado.pointee = .haveData; return buf
            }
            let n = Int(out.frameLength)
            guard n > 0, let ch = out.floatChannelData?[0] else { return }
            var suma: Float = 0
            for i in 0..<n { suma += ch[i] * ch[i] }
            let db = 20 * log10(sqrt(suma / Float(n)) + 1e-7)
            self.candado.lock()
            self.muestras.append(contentsOf: UnsafeBufferPointer(start: ch, count: n))
            // Piso de ruido: baja rápido, sube muy lento. Así el ruido constante del lugar no mueve las ondas.
            if db < self.pisoDb { self.pisoDb = db } else { self.pisoDb += 0.004 }
            self.pisoDb = min(max(self.pisoDb, -78), -30)
            let nivel = min(max((db - (self.pisoDb + 9)) / 27, 0), 1)
            if nivel > self.pico { self.pico = nivel }
            self.candado.unlock()
        }
        e.prepare()
        try e.start()
        engine = e
        inicio = Date()
    }

    /// Nivel más alto (0…1) desde la última lectura.
    func tomarPico() -> CGFloat {
        candado.lock(); let p = pico; pico = 0; candado.unlock()
        return CGFloat(p)
    }

    var segundos: Double { candado.lock(); let n = muestras.count; candado.unlock(); return Double(n) / 16000 }

    func terminar() -> [Float] {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        candado.lock(); let m = muestras; muestras.removeAll(); candado.unlock()
        return m
    }
}

func escribirWAV(_ muestras: [Float], a url: URL) throws {
    var d = Data(capacity: 44 + muestras.count * 2)
    func le32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
    func le16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
    let bytes = UInt32(muestras.count * 2)
    d.append("RIFF".data(using: .ascii)!); le32(36 + bytes); d.append("WAVE".data(using: .ascii)!)
    d.append("fmt ".data(using: .ascii)!); le32(16); le16(1); le16(1); le32(16000); le32(32000); le16(2); le16(16)
    d.append("data".data(using: .ascii)!); le32(bytes)
    var pcm = [Int16](repeating: 0, count: muestras.count)
    for i in 0..<muestras.count { pcm[i] = Int16(max(-1, min(1, muestras[i])) * 32767) }
    pcm.withUnsafeBufferPointer { d.append(UnsafeBufferPointer(start: UnsafeRawPointer($0.baseAddress!).assumingMemoryBound(to: UInt8.self), count: muestras.count * 2)) }
    try d.write(to: url)
}

// MARK: - Whisper (servidor local de whisper.cpp)

final class Transcriptor {
    private var proc: Process?
    let puerto: Int
    private(set) var listo = false
    var alCambiar: (() -> Void)?
    private(set) var error: String?

    init(puerto: Int) { self.puerto = puerto }

    static func binario() -> String? {
        for p in ["/opt/homebrew/bin/whisper-server", "/usr/local/bin/whisper-server"] where FileManager.default.isExecutableFile(atPath: p) { return p }
        return nil
    }

    func arrancar(cfg: Config, pista: String) {
        guard let bin = Transcriptor.binario() else { error = "Falta whisper-server (brew install whisper-cpp)"; alCambiar?(); return }
        let modelo = BASE.appendingPathComponent(cfg.modelo_voz).path
        guard FileManager.default.fileExists(atPath: modelo) else { error = "Falta el modelo de voz"; alCambiar?(); return }
        // Limpia un servidor viejo que se haya quedado en el mismo puerto
        let limpia = Process(); limpia.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        limpia.arguments = ["-f", "whisper-server.*--port \(puerto)"]; try? limpia.run(); limpia.waitUntilExit()

        var args = ["-m", modelo, "-l", cfg.idioma, "--host", "127.0.0.1", "--port", "\(puerto)", "-t", "4", "-nt", "-sns", "--prompt", pista]
        let vad = BASE.appendingPathComponent(cfg.modelo_vad).path
        if FileManager.default.fileExists(atPath: vad) { args += ["--vad", "-vm", vad, "-vsd", "400", "-vp", "120"] }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin); p.arguments = args
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        p.terminationHandler = { [weak self] _ in DispatchQueue.main.async { self?.listo = false; self?.alCambiar?() } }
        do { try p.run() } catch { self.error = "No arrancó whisper-server"; alCambiar?(); return }
        proc = p
        esperarListo(intento: 0)
    }

    private func esperarListo(intento: Int) {
        guard intento < 240 else { error = "El modelo de voz no cargó"; alCambiar?(); return }
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(puerto)/")!); r.timeoutInterval = 1
        URLSession.shared.dataTask(with: r) { [weak self] _, resp, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if (resp as? HTTPURLResponse) != nil { self.listo = true; self.error = nil; self.alCambiar?() }
                else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self.esperarListo(intento: intento + 1) } }
            }
        }.resume()
    }

    func transcribir(wav: URL, intento: Int = 0, hecho: @escaping (String?) -> Void) {
        if !listo {
            if intento > 120 || error != nil { hecho(nil); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self.transcribir(wav: wav, intento: intento + 1, hecho: hecho) }
            return
        }
        guard let audio = try? Data(contentsOf: wav) else { hecho(nil); return }
        let limite = "dicta-\(UUID().uuidString)"
        var cuerpo = Data()
        func campo(_ n: String, _ v: String) { cuerpo.append("--\(limite)\r\nContent-Disposition: form-data; name=\"\(n)\"\r\n\r\n\(v)\r\n".data(using: .utf8)!) }
        campo("temperature", "0.0"); campo("temperature_inc", "0.2"); campo("response_format", "json")
        cuerpo.append("--\(limite)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\nContent-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        cuerpo.append(audio); cuerpo.append("\r\n--\(limite)--\r\n".data(using: .utf8)!)
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(puerto)/inference")!)
        r.httpMethod = "POST"; r.timeoutInterval = 180
        r.setValue("multipart/form-data; boundary=\(limite)", forHTTPHeaderField: "Content-Type")
        URLSession.shared.uploadTask(with: r, from: cuerpo) { d, _, _ in
            var texto: String?
            if let d = d, let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { texto = o["text"] as? String }
            DispatchQueue.main.async { hecho(texto) }
        }.resume()
    }

    func apagar() { proc?.terminationHandler = nil; proc?.terminate(); proc = nil; listo = false }
}

// MARK: - Claude (pulido). Se arranca al empezar a grabar para que ya esté caliente al terminar.

final class Pulidor {
    private var proc: Process?
    private var entrada: FileHandle?
    private var bufer = Data()
    private var calentado = false
    private var pendiente: String?
    private var alTerminar: ((String?) -> Void)?
    private var ficha = 0
    private(set) var ultimoError: String?

    func arrancar(sistema: String, modelo: String) {
        cerrar()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", "exec claude \"$@\"", "dicta", "-p", "--model", modelo, "--system-prompt", sistema,
                       "--tools", "", "--setting-sources", "", "--strict-mcp-config", "--disable-slash-commands",
                       "--no-session-persistence", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]
        var env = ProcessInfo.processInfo.environment
        env["MAX_THINKING_TOKENS"] = "0"
        p.environment = env
        p.currentDirectoryURL = URL(fileURLWithPath: NSTemporaryDirectory())
        let pin = Pipe(), pout = Pipe()
        p.standardInput = pin; p.standardOutput = pout; p.standardError = FileHandle.nullDevice
        let miFicha = ficha
        pout.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            // Al cerrarse Claude hay que soltar la lectura aquí mismo; si no, se queda girando y gasta procesador.
            if d.isEmpty { h.readabilityHandler = nil }
            DispatchQueue.main.async {
                guard let self = self, self.ficha == miFicha else { return }
                if d.isEmpty { h.readabilityHandler = nil; self.fallar("Claude se cerró"); return }
                self.recibir(d)
            }
        }
        do { try p.run() } catch { ultimoError = "No se pudo abrir Claude"; return }
        proc = p; entrada = pin.fileHandleForWriting
        calentado = false; pendiente = nil; ultimoError = nil
        enviar("hola")   // calentamiento: abre la sesión y deja listo el prompt
    }

    private func enviar(_ texto: String) {
        let msg: [String: Any] = ["type": "user", "message": ["role": "user", "content": "<dictado>\(texto)</dictado>"]]
        guard let d = try? JSONSerialization.data(withJSONObject: msg), let h = entrada else { return }
        do { try h.write(contentsOf: d + "\n".data(using: .utf8)!) } catch { fallar("Claude no recibe") }
    }

    private func recibir(_ d: Data) {
        bufer.append(d)
        while let nl = bufer.firstIndex(of: 0x0A) {
            let linea = bufer.subdata(in: bufer.startIndex..<nl)
            bufer.removeSubrange(bufer.startIndex...nl)
            guard let o = try? JSONSerialization.jsonObject(with: linea) as? [String: Any], o["type"] as? String == "result" else { continue }
            let esError = (o["is_error"] as? Bool) ?? false
            let texto = o["result"] as? String
            if !calentado {
                if esError { fallar(texto ?? "Claude devolvió un error"); return }
                calentado = true
                if let t = pendiente { pendiente = nil; enviar(t) }
            } else {
                if esError { fallar(texto ?? "Claude devolvió un error") } else { entregar(texto) }
            }
        }
    }

    private func entregar(_ t: String?) { let f = alTerminar; alTerminar = nil; f?(t); cerrar() }
    private func fallar(_ motivo: String) { ultimoError = String(motivo.prefix(120)); entregar(nil) }

    func pulir(_ texto: String, espera: Double, hecho: @escaping (String?) -> Void) {
        guard proc != nil, proc!.isRunning else { ultimoError = ultimoError ?? "Claude no está disponible"; hecho(nil); return }
        alTerminar = hecho
        if calentado { enviar(texto) } else { pendiente = texto }
        let miFicha = ficha
        DispatchQueue.main.asyncAfter(deadline: .now() + espera) { [weak self] in
            guard let self = self, self.ficha == miFicha, self.alTerminar != nil else { return }
            self.fallar("Claude tardó más de \(Int(espera)) s")
        }
    }

    func cerrar() {
        ficha += 1
        alTerminar = nil; pendiente = nil
        try? entrada?.close(); entrada = nil
        if let p = proc, p.isRunning { p.terminate() }
        proc = nil; bufer.removeAll()
    }
}

// MARK: - Panel con ondas

final class PanelView: NSView {
    enum Fase { case grabando, transcribiendo, puliendo, aviso(String) }
    static let tam = NSSize(width: 452, height: 132)
    static let barras = 96

    var fase: Fase = .grabando
    var niveles = [CGFloat](repeating: 0, count: PanelView.barras)
    var etiquetaModo = "Claude"
    var conClaude = true
    var teclas = ["⌥", "Espacio"]
    var onda: CGFloat = 0   // animación mientras procesa

    override var isFlipped: Bool { true }
    // Clic y arrastre mueve el panel, sin quitarle el foco a la app donde se va a pegar
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }

    func empujar(_ v: CGFloat) { niveles.removeFirst(); niveles.append(v) }
    func limpiar() { niveles = [CGFloat](repeating: 0, count: PanelView.barras) }

    private func texto(_ s: String, _ tam: CGFloat, _ peso: NSFont.Weight, _ color: NSColor) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: tam, weight: peso), .foregroundColor: color])
    }

    /// Dibuja una tecla y devuelve su ancho. `xDerecha` es el borde derecho.
    private func tecla(_ s: String, xDerecha: CGFloat, yCentro: CGFloat) -> CGFloat {
        let t = texto(s, 12.5, .semibold, NSColor(white: 1, alpha: 0.92))
        let w = max(26, ceil(t.size().width) + 16), h: CGFloat = 24
        let r = NSRect(x: xDerecha - w, y: yCentro - h / 2, width: w, height: h)
        NSColor(white: 1, alpha: 0.13).setFill()
        NSBezierPath(roundedRect: r, xRadius: 6.5, yRadius: 6.5).fill()
        t.draw(at: NSPoint(x: r.midX - t.size().width / 2, y: r.midY - t.size().height / 2))
        return w
    }

    override func draw(_ dirtyRect: NSRect) {
        let b = bounds
        // Fondo
        let fondo = NSBezierPath(roundedRect: b.insetBy(dx: 0.75, dy: 0.75), xRadius: 26, yRadius: 26)
        NSColor(calibratedRed: 0.105, green: 0.108, blue: 0.122, alpha: 0.985).setFill(); fondo.fill()
        NSColor(white: 1, alpha: 0.16).setStroke(); fondo.lineWidth = 1.2; fondo.stroke()

        // Ondas
        let x0: CGFloat = 34, x1 = b.width - 34, cy: CGFloat = 46, altoMax: CGFloat = 60
        let n = PanelView.barras
        let paso = (x1 - x0) / CGFloat(n)
        let ancho = max(2, paso * 0.52)
        for i in 0..<n {
            var v: CGFloat
            switch fase {
            case .grabando: v = niveles[i]
            case .transcribiendo, .puliendo:
                // Una ola suave que recorre la línea mientras se procesa
                let f = CGFloat(i) / CGFloat(n)
                let d = abs(f - onda.truncatingRemainder(dividingBy: 1.3) + 0.15)
                v = max(0, 0.34 - d * 2.2) * (0.75 + 0.25 * sin(CGFloat(i) * 0.9))
            case .aviso: v = 0
            }
            let x = x0 + CGFloat(i) * paso + (paso - ancho) / 2
            if v < 0.02 {
                NSColor(white: 1, alpha: 0.34).setFill()
                NSBezierPath(ovalIn: NSRect(x: x + ancho / 2 - 1.1, y: cy - 1.1, width: 2.2, height: 2.2)).fill()
            } else {
                let h = max(3, v * altoMax)
                NSColor(white: 1, alpha: min(1, 0.42 + v * 0.9)).setFill()
                NSBezierPath(roundedRect: NSRect(x: x, y: cy - h / 2, width: ancho, height: h), xRadius: ancho / 2, yRadius: ancho / 2).fill()
            }
        }
        if case .aviso(let m) = fase {
            let t = texto(m, 14, .medium, NSColor(white: 1, alpha: 0.9))
            NSColor(calibratedRed: 0.105, green: 0.108, blue: 0.122, alpha: 1).setFill()
            NSRect(x: b.midX - t.size().width / 2 - 12, y: cy - 12, width: t.size().width + 24, height: 24).fill()
            t.draw(at: NSPoint(x: b.midX - t.size().width / 2, y: cy - t.size().height / 2))
        }

        // Barra inferior
        let barra = NSRect(x: 9, y: b.height - 9 - 44, width: b.width - 18, height: 44)
        NSColor(white: 1, alpha: 0.05).setFill()
        NSBezierPath(roundedRect: barra, xRadius: 17, yRadius: 17).fill()
        let by = barra.midY
        let gris = NSColor(white: 1, alpha: 0.52)

        // Izquierda: modo o estado
        let naranja = NSColor(calibratedRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)
        let marca = texto("✳︎", 16, .bold, conClaude ? naranja : gris)
        marca.draw(at: NSPoint(x: barra.minX + 16, y: by - marca.size().height / 2 - 0.5))
        var izquierda = etiquetaModo
        switch fase {
        case .transcribiendo: izquierda = "Transcribiendo…"
        case .puliendo: izquierda = "Puliendo con Claude…"
        default: break
        }
        let ti = texto(izquierda, 14, .medium, gris)
        ti.draw(at: NSPoint(x: barra.minX + 40, y: by - ti.size().height / 2))

        // Derecha: teclas
        var x = barra.maxX - 12
        x -= tecla("esc", xDerecha: x, yCentro: by) + 8
        let tc = texto("Cancelar", 14, .medium, gris)
        x -= tc.size().width; tc.draw(at: NSPoint(x: x, y: by - tc.size().height / 2))
        if case .grabando = fase {
            x -= 18
            for k in teclas.reversed() { x -= tecla(k, xDerecha: x, yCentro: by) + 5 }
            x -= 3
            let td = texto("Detener", 14, .medium, gris)
            x -= td.size().width; td.draw(at: NSPoint(x: x, y: by - td.size().height / 2))
        }
    }
}

final class PanelSinFoco: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class PanelFlotante {
    static let claveX = "panelX", claveY = "panelY"
    let vista = PanelView(frame: NSRect(origin: .zero, size: PanelView.tam))
    private let panel: NSPanel
    private var reloj: Timer?
    private var suave: CGFloat = 0
    private var turno = 0
    var fuenteNivel: (() -> CGFloat)?

    init() {
        panel = PanelSinFoco(contentRect: NSRect(origin: .zero, size: PanelView.tam), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
        panel.level = .statusBar; panel.ignoresMouseEvents = false; panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = vista
        // Recuerda dónde lo dejó Saúl
        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: panel, queue: .main) { [weak self] _ in
            guard let self = self, self.panel.isVisible, !self.colocando else { return }
            UserDefaults.standard.set(Double(self.panel.frame.origin.x), forKey: PanelFlotante.claveX)
            UserDefaults.standard.set(Double(self.panel.frame.origin.y), forKey: PanelFlotante.claveY)
        }
    }

    private var colocando = false

    /// Posición guardada si sigue cayendo dentro de alguna pantalla; si no, abajo al centro.
    private func colocar() {
        colocando = true; defer { colocando = false }
        let d = UserDefaults.standard
        if d.object(forKey: PanelFlotante.claveX) != nil {
            let r = NSRect(x: d.double(forKey: PanelFlotante.claveX), y: d.double(forKey: PanelFlotante.claveY), width: PanelView.tam.width, height: PanelView.tam.height)
            if NSScreen.screens.contains(where: { $0.visibleFrame.intersection(r).width > 120 && $0.visibleFrame.intersection(r).height > 60 }) {
                panel.setFrameOrigin(r.origin); return
            }
        }
        let pantalla = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }) ?? NSScreen.main
        if let f = pantalla?.visibleFrame { panel.setFrameOrigin(NSPoint(x: f.midX - PanelView.tam.width / 2, y: f.minY + 96)) }
    }

    func regresarAlCentro() {
        UserDefaults.standard.removeObject(forKey: PanelFlotante.claveX); UserDefaults.standard.removeObject(forKey: PanelFlotante.claveY)
        if panel.isVisible { colocar() }
    }

    func mostrar(_ fase: PanelView.Fase) {
        turno += 1
        vista.fase = fase
        if case .grabando = fase { vista.limpiar(); suave = 0 }
        if !panel.isVisible { colocar() }   // mientras está a la vista no se mueve solo
        if !panel.isVisible { panel.alphaValue = 0; panel.orderFrontRegardless(); panel.animator().alphaValue = 1 }
        vista.needsDisplay = true
        if reloj == nil {
            let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tic() }
            RunLoop.main.add(t, forMode: .common); reloj = t
        }
    }

    func fase(_ f: PanelView.Fase) { vista.fase = f; vista.needsDisplay = true }

    private func tic() {
        switch vista.fase {
        case .grabando:
            let crudo = fuenteNivel?() ?? 0
            // Sube rápido, baja suave: las barras siguen la voz sin temblar
            suave += (crudo - suave) * (crudo > suave ? 0.65 : 0.22)
            vista.empujar(suave < 0.035 ? 0 : suave)
        case .transcribiendo, .puliendo: vista.onda += 0.022
        case .aviso: break
        }
        vista.needsDisplay = true
    }

    func ocultar(tras seg: Double = 0) {
        let miTurno = turno
        DispatchQueue.main.asyncAfter(deadline: .now() + seg) { [weak self] in
            guard let self = self, self.turno == miTurno else { return }
            self.reloj?.invalidate(); self.reloj = nil
            self.panel.orderOut(nil)
        }
    }
}

// MARK: - Atajos globales (Carbon)

func parsearAtajo(_ s: String) -> (UInt32, UInt32, [String]) {
    let teclas: [String: (Int, String)] = [
        "space": (kVK_Space, "Espacio"), "espacio": (kVK_Space, "Espacio"), "return": (kVK_Return, "↩"), "tab": (kVK_Tab, "⇥"),
        "f1": (kVK_F1, "F1"), "f2": (kVK_F2, "F2"), "f3": (kVK_F3, "F3"), "f4": (kVK_F4, "F4"), "f5": (kVK_F5, "F5"), "f6": (kVK_F6, "F6"),
        "f7": (kVK_F7, "F7"), "f8": (kVK_F8, "F8"), "f9": (kVK_F9, "F9"), "f10": (kVK_F10, "F10"), "f11": (kVK_F11, "F11"), "f12": (kVK_F12, "F12"),
        "a": (kVK_ANSI_A, "A"), "b": (kVK_ANSI_B, "B"), "c": (kVK_ANSI_C, "C"), "d": (kVK_ANSI_D, "D"), "e": (kVK_ANSI_E, "E"), "f": (kVK_ANSI_F, "F"),
        "g": (kVK_ANSI_G, "G"), "h": (kVK_ANSI_H, "H"), "i": (kVK_ANSI_I, "I"), "j": (kVK_ANSI_J, "J"), "k": (kVK_ANSI_K, "K"), "l": (kVK_ANSI_L, "L"),
        "m": (kVK_ANSI_M, "M"), "n": (kVK_ANSI_N, "N"), "o": (kVK_ANSI_O, "O"), "p": (kVK_ANSI_P, "P"), "q": (kVK_ANSI_Q, "Q"), "r": (kVK_ANSI_R, "R"),
        "s": (kVK_ANSI_S, "S"), "t": (kVK_ANSI_T, "T"), "u": (kVK_ANSI_U, "U"), "v": (kVK_ANSI_V, "V"), "w": (kVK_ANSI_W, "W"), "x": (kVK_ANSI_X, "X"),
        "y": (kVK_ANSI_Y, "Y"), "z": (kVK_ANSI_Z, "Z")]
    var mods: UInt32 = 0, codigo = UInt32(kVK_Space), caps: [String] = [], nombreTecla = "Espacio"
    for parte in s.lowercased().components(separatedBy: "+").map({ $0.trimmingCharacters(in: .whitespaces) }) {
        switch parte {
        case "option", "opcion", "opción", "alt": mods |= UInt32(optionKey); caps.append("⌥")
        case "control", "ctrl": mods |= UInt32(controlKey); caps.append("⌃")
        case "command", "cmd": mods |= UInt32(cmdKey); caps.append("⌘")
        case "shift": mods |= UInt32(shiftKey); caps.append("⇧")
        default: if let t = teclas[parte] { codigo = UInt32(t.0); nombreTecla = t.1 }
        }
    }
    return (codigo, mods, caps + [nombreTecla])
}

var manejadorAtajo: ((UInt32, Bool) -> Void)?   // (id, presionada)

func instalarManejadorCarbon() {
    var tipos = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                 EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
    InstallEventHandler(GetApplicationEventTarget(), { _, evento, _ in
        var hk = EventHotKeyID()
        GetEventParameter(evento, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
        let presionada = GetEventKind(evento) == UInt32(kEventHotKeyPressed)
        manejadorAtajo?(hk.id, presionada)
        return noErr
    }, 2, &tipos, nil, nil)
}

func registrarAtajo(id: UInt32, codigo: UInt32, mods: UInt32) -> EventHotKeyRef? {
    var ref: EventHotKeyRef?
    let hkid = EventHotKeyID(signature: OSType(0x44435441), id: id)   // 'DCTA'
    let st = RegisterEventHotKey(codigo, mods, hkid, GetApplicationEventTarget(), 0, &ref)
    return st == noErr ? ref : nil
}

// MARK: - Pegado

func pegar(_ texto: String) -> Bool {
    let pb = NSPasteboard.general
    pb.clearContents(); pb.setString(texto, forType: .string)
    guard AXIsProcessTrusted() else { return false }
    let src = CGEventSource(stateID: .hidSystemState)
    let abajo = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true)
    let arriba = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
    abajo?.flags = .maskCommand; arriba?.flags = .maskCommand
    abajo?.post(tap: .cghidEventTap); arriba?.post(tap: .cghidEventTap)
    return true
}

// MARK: - Pausar lo que esté sonando mientras se dicta

final class Reproduccion {
    private let cola = DispatchQueue(label: "dicta.reproduccion")
    private var pausadaPorMi = false
    // Se corre con osascript (binario de Apple), que sí puede consultar qué está sonando.
    private static let guion = """
    function run(argv) {
      ObjC.import('Foundation');
      $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework/').load;
      const R = $.NSClassFromString('MRNowPlayingRequest');
      if (argv[0] === 'pausar') {
        if (!R.localIsPlaying) return 'no';
        ObjC.bindFunction('MRMediaRemoteSendCommand', ['bool', ['int', 'id']]);
        $.MRMediaRemoteSendCommand(1, $());
        return 'si';
      }
      return R.localIsPlaying ? 'sonando' : 'quieto';
    }
    """

    private func jxa(_ orden: String) -> String {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-l", "JavaScript", "-e", Reproduccion.guion, orden]
        let salida = Pipe(); p.standardOutput = salida; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return "" }
        let d = salida.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        return (String(data: d, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func pausar() { cola.async { if self.jxa("pausar") == "si" { self.pausadaPorMi = true } } }

    /// Reanuda solo si Dicta fue quien pausó y sigue en pausa (si Saúl ya le dio play, no se toca).
    func reanudar() {
        cola.async {
            guard self.pausadaPorMi else { return }
            self.pausadaPorMi = false
            if self.jxa("estado") == "quieto" { DispatchQueue.main.async { Reproduccion.teclaPlay() } }
        }
    }

    static func teclaPlay() {
        func tecla(_ abajo: Bool) {
            let ev = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: abajo ? 0xa00 : 0xb00),
                                        timestamp: 0, windowNumber: 0, context: nil, subtype: 8, data1: (16 << 16) | ((abajo ? 0xa : 0xb) << 8), data2: -1)
            ev?.cgEvent?.post(tap: .cghidEventTap)
        }
        tecla(true); usleep(30000); tecla(false)
    }
}

// MARK: - Utilidades

func fechaISO() -> String { let f = ISO8601DateFormatter(); f.timeZone = .current; return f.string(from: Date()) }

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    enum Estado { case libre, grabando, procesando }
    var cfg = Config.cargar()
    var estado = Estado.libre
    let grabadora = Grabadora()
    var transcriptor: Transcriptor!
    let pulidor = Pulidor()
    let panel = PanelFlotante()
    let reproduccion = Reproduccion()
    var item: NSStatusItem!
    var refEsc: EventHotKeyRef?
    var momentoPresion = Date()
    var iniciadaConEstaPresion = false
    var appDestino = ""
    var cancelado = false
    var topeGrabacion: DispatchWorkItem?
    var atajoOK = false

    func applicationDidFinishLaunching(_ n: Notification) {
        try? FileManager.default.removeItem(at: BASE.appendingPathComponent("historial"))
        try? FileManager.default.removeItem(at: BASE.appendingPathComponent("ultimo.wav"))
        if let viejos = try? FileManager.default.contentsOfDirectory(atPath: NSTemporaryDirectory()) {
            for f in viejos where f.hasPrefix("dicta-") && f.hasSuffix(".wav") { try? FileManager.default.removeItem(atPath: NSTemporaryDirectory() + f) }
        }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu(); menu.delegate = self; item.menu = menu
        icono()

        let vocab = Vocabulario.cargar()
        transcriptor = Transcriptor(puerto: cfg.puerto)
        transcriptor.alCambiar = { [weak self] in self?.icono(); anotar("Voz: \(self?.transcriptor.error ?? (self?.transcriptor.listo == true ? "modelo listo" : "servidor detenido"))") }
        transcriptor.arrancar(cfg: cfg, pista: vocab.pistaWhisper)

        panel.fuenteNivel = { [weak self] in self?.grabadora.tomarPico() ?? 0 }
        let (codigo, mods, caps) = parsearAtajo(cfg.atajo)
        panel.vista.teclas = caps
        instalarManejadorCarbon()
        manejadorAtajo = { [weak self] id, presionada in self?.atajo(id: id, presionada: presionada) }
        atajoOK = registrarAtajo(id: 1, codigo: codigo, mods: mods) != nil
        anotar("Dicta abierta · atajo \(caps.joined(separator: " ")) \(atajoOK ? "registrado" : "NO se pudo registrar") · accesibilidad \(AXIsProcessTrusted() ? "sí" : "no") · micrófono \(AVCaptureDevice.authorizationStatus(for: .audio).rawValue)")
        if !cfg.primer_arranque_hecho {
            cfg.primer_arranque_hecho = true; cfg.guardar()
            do { try SMAppService.mainApp.register(); anotar("Se agregó a los ítems de inicio de sesión") } catch { anotar("No se pudo agregar al inicio de sesión: \(error.localizedDescription)") }
        }

        if !AXIsProcessTrusted() {
            _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        }
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { AVCaptureDevice.requestAccess(for: .audio) { _ in } }
    }

    func applicationWillTerminate(_ n: Notification) { transcriptor.apagar(); pulidor.cerrar() }

    func icono() {
        let nombre: String
        switch estado {
        case .grabando: nombre = "record.circle.fill"
        case .procesando: nombre = "ellipsis.circle"
        case .libre: nombre = transcriptor?.listo == true ? "waveform" : "waveform.slash"
        }
        let img = NSImage(systemSymbolName: nombre, accessibilityDescription: "Dicta")
        img?.isTemplate = true
        item.button?.image = img
        item.button?.contentTintColor = estado == .grabando ? .systemRed : nil
    }

    func sonido(_ nombre: String) { if cfg.sonidos { NSSound(named: nombre)?.play() } }

    // MARK: Atajo

    func atajo(id: UInt32, presionada: Bool) {
        if id == 2 { if presionada { cancelar() }; return }
        if presionada {
            switch estado {
            case .libre: momentoPresion = Date(); iniciadaConEstaPresion = true; empezar()
            case .grabando: iniciadaConEstaPresion = false; terminar()
            case .procesando: break
            }
        } else if estado == .grabando && iniciadaConEstaPresion {
            iniciadaConEstaPresion = false
            // Si se mantuvo presionado más de 1 s, soltar = terminar (mantener para hablar)
            if cfg.mantener_para_hablar && Date().timeIntervalSince(momentoPresion) >= 1.0 { terminar() }
        }
    }

    // MARK: Flujo

    func empezar() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { ok in DispatchQueue.main.async { if ok { self.empezar() } } }
            return
        case .denied, .restricted:
            aviso("Falta permiso de micrófono")
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
            return
        default: break
        }
        cfg = Config.cargar()
        if let e = transcriptor.error { aviso(e); anotar("No se puede dictar: \(e)"); return }
        appDestino = NSWorkspace.shared.frontmostApplication?.localizedName ?? ""
        cancelado = false
        do { try grabadora.empezar() } catch { aviso(error.localizedDescription); anotar("Micrófono: \(error.localizedDescription)"); return }
        estado = .grabando; icono()
        if cfg.pausar_reproduccion { reproduccion.pausar() }
        if cfg.pulir_con_claude { pulidor.arrancar(sistema: Vocabulario.cargar().promptSistema(), modelo: cfg.modelo_claude) }
        panel.vista.conClaude = cfg.pulir_con_claude
        panel.vista.etiquetaModo = cfg.pulir_con_claude ? "Claude" : "Solo voz"
        panel.mostrar(.grabando)
        sonido("Tink")
        if refEsc == nil { refEsc = registrarAtajo(id: 2, codigo: UInt32(kVK_Escape), mods: 0) }
        let tope = DispatchWorkItem { [weak self] in if self?.estado == .grabando { self?.terminar() } }
        topeGrabacion = tope
        DispatchQueue.main.asyncAfter(deadline: .now() + 600, execute: tope)
    }

    func soltarEsc() { if let r = refEsc { UnregisterEventHotKey(r); refEsc = nil } }

    func cancelar() {
        guard estado != .libre else { return }
        cancelado = true
        topeGrabacion?.cancel()
        if estado == .grabando { _ = grabadora.terminar() }
        pulidor.cerrar()
        estado = .libre; icono(); soltarEsc()
        reproduccion.reanudar()
        panel.ocultar()
        sonido("Funk")
    }

    func aviso(_ m: String, seg: Double = 2.2) {
        panel.mostrar(.aviso(m)); panel.ocultar(tras: seg)
    }

    func terminar() {
        guard estado == .grabando else { return }
        topeGrabacion?.cancel()
        let duracion = grabadora.segundos
        let muestras = grabadora.terminar()
        if duracion < 0.4 {   // toque accidental
            pulidor.cerrar(); estado = .libre; icono(); soltarEsc(); reproduccion.reanudar(); panel.ocultar(); return
        }
        estado = .procesando; icono()
        sonido("Pop")
        panel.fase(.transcribiendo)
        // El audio vive solo unos segundos en una carpeta temporal y se borra al transcribir
        let wav = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("dicta-\(UUID().uuidString).wav")
        try? escribirWAV(muestras, a: wav)
        procesar(wav: wav, duracion: duracion)
    }

    func procesar(wav: URL, duracion: Double) {
        let vocab = Vocabulario.cargar()
        let t0 = Date()
        transcriptor.transcribir(wav: wav) { [weak self] crudo in
            try? FileManager.default.removeItem(at: wav)   // nunca se guarda el audio
            guard let self = self, !self.cancelado else { return }
            let msVoz = Int(Date().timeIntervalSince(t0) * 1000)
            guard let crudo = crudo else { self.finalizar(nil, error: "No se pudo transcribir"); return }
            let limpio = vocab.aplicarForzados(limpiarSalidaWhisper(crudo, pista: vocab.pistaWhisper))
            if limpio.isEmpty { self.finalizar(nil, error: "No se oyó nada"); return }
            let registro: [String: Any] = ["fecha": fechaISO(), "app": self.appDestino, "segundos": (duracion * 10).rounded() / 10,
                                           "crudo": limpio, "ms_voz": msVoz]
            guard self.cfg.pulir_con_claude else { self.finalizar(arreglarBasico(limpio), registro: registro); return }
            self.panel.fase(.puliendo)
            let t1 = Date()
            self.pulidor.pulir(limpio, espera: self.cfg.espera_claude_seg) { [weak self] salida in
                guard let self = self, !self.cancelado else { return }
                var reg = registro
                reg["ms_claude"] = Int(Date().timeIntervalSince(t1) * 1000)
                reg["modelo"] = self.cfg.modelo_claude
                var final = arreglarBasico(limpio)
                if let s = salida?.trimmingCharacters(in: .whitespacesAndNewlines), s != "[vacío]", salidaConfiable(entrada: limpio, salida: s) {
                    final = vocab.aplicarForzados(s)
                } else {
                    reg["sin_pulir"] = self.pulidor.ultimoError ?? (salida == nil ? "sin respuesta" : "respuesta descartada")
                }
                self.finalizar(final, registro: reg)
            }
        }
    }

    func finalizar(_ texto: String?, registro: [String: Any] = [:], error: String? = nil) {
        pulidor.cerrar()
        estado = .libre; icono(); soltarEsc()
        reproduccion.reanudar()
        guard let texto = texto, !texto.isEmpty else {
            sonido("Funk"); aviso(error ?? "No se oyó nada", seg: 1.4); anotar("Sin texto: \(error ?? "no se oyó nada")"); return
        }
        let reg = registro   // solo para el renglón del registro (tiempos); el texto no se guarda en ningún lado
        let pegado = pegar(texto)
        anotar("Dictado \(reg["segundos"] ?? 0) s → \(numPalabras(texto)) palabras · voz \(reg["ms_voz"] ?? 0) ms · claude \(reg["ms_claude"] ?? "-") ms\(reg["sin_pulir"].map { " · SIN PULIR: \($0)" } ?? "") · \(pegado ? "pegado" : "solo copiado (falta Accesibilidad)")")
        if pegado { panel.ocultar() }
        else { aviso("Copiado. Pega con ⌘V (falta permiso de Accesibilidad)", seg: 3) }
    }

    // MARK: Menú

    func menuNeedsUpdate(_ menu: NSMenu) {
        cfg = Config.cargar()
        menu.removeAllItems()
        let (_, _, caps) = parsearAtajo(cfg.atajo)
        let estadoVoz = transcriptor.error ?? (transcriptor.listo ? "Voz lista" : "Cargando modelo de voz…")
        let cab = NSMenuItem(title: "\(estadoVoz) · atajo \(caps.joined(separator: " "))\(atajoOK ? "" : " (ocupado por otra app)")", action: nil, keyEquivalent: "")
        cab.isEnabled = false; menu.addItem(cab)
        if !AXIsProcessTrusted() {
            menu.addItem(mi("⚠︎ Dar permiso de Accesibilidad (para pegar solo)…", #selector(abrirAccesibilidad)))
        }
        menu.addItem(.separator())
        menu.addItem(mi(estado == .grabando ? "Detener dictado" : "Dictar ahora", #selector(dictarMenu)))
        let pulir = mi("Pulir con Claude", #selector(alternarPulir)); pulir.state = cfg.pulir_con_claude ? .on : .off; menu.addItem(pulir)
        let modelos = NSMenuItem(title: "Modelo de Claude", action: nil, keyEquivalent: ""); let sub = NSMenu()
        for (id, nombre) in [("sonnet", "Sonnet (más fino, ~2 s)"), ("haiku", "Haiku (más rápido, ~1 s)")] {
            let m = mi(nombre, #selector(elegirModelo(_:))); m.representedObject = id; m.state = cfg.modelo_claude == id ? .on : .off; sub.addItem(m)
        }
        modelos.submenu = sub; menu.addItem(modelos)
        let pausa = mi("Pausar lo que suena mientras dicto", #selector(alternarPausa)); pausa.state = cfg.pausar_reproduccion ? .on : .off; menu.addItem(pausa)
        menu.addItem(.separator())
        menu.addItem(.separator())
        menu.addItem(mi("Editar vocabulario…", #selector(abrirVocabulario)))
        menu.addItem(mi("Editar instrucciones de Claude…", #selector(abrirInstrucciones)))
        menu.addItem(mi("Abrir carpeta de Dicta", #selector(abrirCarpeta)))
        menu.addItem(mi("Regresar el panel abajo al centro", #selector(centrarPanel)))
        let login = mi("Abrir al iniciar sesión", #selector(alternarLogin)); login.state = SMAppService.mainApp.status == .enabled ? .on : .off; menu.addItem(login)
        menu.addItem(.separator())
        menu.addItem(mi("Salir de Dicta", #selector(salir)))
    }

    func mi(_ t: String, _ s: Selector) -> NSMenuItem { let m = NSMenuItem(title: t, action: s, keyEquivalent: ""); m.target = self; return m }

    @objc func dictarMenu() {
        // Deja que el menú se cierre y el foco vuelva a la app donde se va a pegar
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self.estado == .grabando ? self.terminar() : (self.estado == .libre ? self.empezar() : ()) }
    }
    @objc func alternarPulir() { cfg.pulir_con_claude.toggle(); cfg.guardar() }
    @objc func alternarPausa() { cfg.pausar_reproduccion.toggle(); cfg.guardar() }
    @objc func elegirModelo(_ s: NSMenuItem) { if let id = s.representedObject as? String { cfg.modelo_claude = id; cfg.guardar() } }
    @objc func abrirVocabulario() { abrirEnEditor("vocabulario.txt") }
    @objc func abrirInstrucciones() { abrirEnEditor("instrucciones.md") }
    func abrirEnEditor(_ nombre: String) {
        NSWorkspace.shared.open([BASE.appendingPathComponent(nombre)], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
                                configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }
    @objc func abrirCarpeta() { NSWorkspace.shared.open(BASE) }
    @objc func centrarPanel() { panel.regresarAlCentro() }
    @objc func abrirAccesibilidad() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    @objc func alternarLogin() {
        do { if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() } } catch {}
    }
    @objc func salir() { NSApp.terminate(nil) }
}

// MARK: - Pruebas sin interfaz

func capturar(a ruta: String, estado: String) {
    let v = PanelView(frame: NSRect(origin: .zero, size: PanelView.tam))
    switch estado {
    case "silencio": v.fase = .grabando
    case "transcribiendo": v.fase = .transcribiendo; v.onda = 0.55
    case "puliendo": v.fase = .puliendo; v.onda = 0.8
    case "aviso": v.fase = .aviso("No se oyó nada")
    default:
        v.fase = .grabando
        // Voz simulada: sílabas con pausas, como en un dictado real
        var s: CGFloat = 0
        for i in 0..<PanelView.barras {
            let t = CGFloat(i)
            let silaba = max(0, sin(t * 0.21 + 0.4)) * (0.55 + 0.45 * sin(t * 0.045 + 1))
            let pausa: CGFloat = (i > 30 && i < 36) || i > 86 ? 0 : 1
            let crudo = silaba * pausa * (0.8 + 0.2 * sin(t * 1.7))
            s += (crudo - s) * (crudo > s ? 0.65 : 0.22)
            v.niveles[i] = s < 0.035 ? 0 : s
        }
    }
    let escala: CGFloat = 2
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(PanelView.tam.width * escala), pixelsHigh: Int(PanelView.tam.height * escala),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = PanelView.tam
    v.cacheDisplay(in: v.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: ruta))
    print("captura: \(ruta)")
}

func autoprueba(wav: String, pulir: Bool) {
    var cfg = Config.cargar(); cfg.puerto += 1   // no estorba a la app si está abierta
    let vocab = Vocabulario.cargar()
    let tr = Transcriptor(puerto: cfg.puerto)
    let pul = Pulidor()
    let tCarga = Date()
    tr.arrancar(cfg: cfg, pista: vocab.pistaWhisper)
    if pulir { pul.arrancar(sistema: vocab.promptSistema(), modelo: cfg.modelo_claude) }
    func salir(_ o: [String: Any]) {
        tr.apagar(); pul.cerrar()
        let d = try! JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        print(String(data: d, encoding: .utf8)!); exit(0)
    }
    func cuandoListo(_ f: @escaping () -> Void) {
        if tr.listo { f() } else if tr.error != nil { salir(["error": tr.error!]) }
        else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { cuandoListo(f) } }
    }
    let habla = CommandLine.arguments.firstIndex(of: "--habla").flatMap { Double(CommandLine.arguments[$0 + 1]) } ?? 0
    cuandoListo {
      DispatchQueue.main.asyncAfter(deadline: .now() + habla) {   // simula el tiempo que Saúl está hablando
        let msCarga = Int(Date().timeIntervalSince(tCarga) * 1000)
        let t0 = Date()
        tr.transcribir(wav: URL(fileURLWithPath: wav)) { crudo in
            let msVoz = Int(Date().timeIntervalSince(t0) * 1000)
            guard let crudo = crudo else { salir(["error": "sin transcripción"]); return }
            let limpio = vocab.aplicarForzados(limpiarSalidaWhisper(crudo, pista: vocab.pistaWhisper))
            var o: [String: Any] = ["whisper": crudo.trimmingCharacters(in: .whitespacesAndNewlines), "con_reemplazos": limpio, "ms_carga_modelo": msCarga, "ms_voz": msVoz]
            if !pulir || limpio.isEmpty { salir(o); return }
            let t1 = Date()
            pul.pulir(limpio, espera: 30) { s in
                o["ms_claude"] = Int(Date().timeIntervalSince(t1) * 1000)
                o["claude"] = s ?? "(sin respuesta: \(pul.ultimoError ?? "?"))"
                if let s = s { o["confiable"] = salidaConfiable(entrada: limpio, salida: s) }
                salir(o)
            }
        }
      }
    }
    dispatchMain()
}

@main
struct Principal {
    static func main() {
        let a = CommandLine.arguments
        if let i = a.firstIndex(of: "--captura"), i + 1 < a.count {
            _ = NSApplication.shared
            let e = a.firstIndex(of: "--estado").flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } ?? "hablando"
            capturar(a: a[i + 1], estado: e); return
        }
        if let i = a.firstIndex(of: "--autoprueba"), i + 1 < a.count {
            autoprueba(wav: a[i + 1], pulir: !a.contains("--sin-claude")); return
        }
        let app = NSApplication.shared
        let del = AppDelegate()
        app.delegate = del
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
