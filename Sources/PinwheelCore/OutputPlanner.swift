import Foundation

/// Everything decided about a job's output before any work starts. The
/// converters follow it instead of working things out again.
struct OutputPlan: Sendable, Equatable, Codable {
    var folder: URL
    var baseName: String
    /// Goes in brackets: "photo (converted).png".
    var suffix: String
    /// The format being written (for a folder of PDF pages: the image format).
    /// nil when a tool keeps the original container (e.g. Strip Info on a .mkv).
    var format: OutputFormat?
    /// Extension of the output file; nil when the output is a folder.
    var fileExtension: String?
    /// Why the output isn't where you asked for it, if it isn't.
    var folderNote: String?
}

enum OutputPlanner {
    static func plan(_ request: ConversionRequest, options: ConversionOptions) -> OutputPlan {
        // A combined or merged PDF is named after its first page (first file by name).
        let file = request.isCombinedPDF || request.isMerge ? firstByName(request.files) : request.files[0]
        let (folder, note) = outputFolder(for: file.url, options: options)
        var plan = OutputPlan(
            folder: folder,
            baseName: file.url.deletingPathExtension().lastPathComponent,
            suffix: "converted",
            format: nil,
            fileExtension: nil,
            folderNote: note
        )
        switch request.action {
        case .convert(let format):
            plan.format = format
            if request.isCombinedPDF {
                plan.suffix = "combined"
                plan.fileExtension = OutputFormat.pdf.fileExtension
            } else if file.kind == .pdf, format.kind == .image, PDFConverter.pageCount(of: file.url) > 1 {
                plan.fileExtension = nil  // a folder with one image per page
            } else if file.kind == .presentation, format.kind == .image {
                plan.fileExtension = nil  // a folder with one picture per slide
            } else {
                plan.fileExtension = format.fileExtension
            }
        case .tool(let tool):
            plan.suffix = tool.nameSuffix(options: options)
            if tool == .editMedia, request.mediaEdit?.splits.isEmpty == false { plan.suffix = "split" }
            if tool == .sizeLimit, let bytes = request.sizeLimit {
                plan.suffix = "under \(SizeLimit.title(bytes: bytes))"
            }
            if tool == .archive && request.files.count > 1 {
                plan.baseName = "Archive"
                plan.suffix = "\(request.files.count) items"
            } else if tool == .extract || file.kind == .archive {
                plan.baseName = ArchiveTools.baseName(of: file.url)
            }
            (plan.format, plan.fileExtension) = toolOutput(tool, for: file, request: request, options: options)
            if tool == .transcribe, case .transcribe(let spec)? = request.parameters {
                plan.suffix = spec.output.isSubtitles ? "subtitles" : "transcript"
                (plan.format, plan.fileExtension) = (nil, spec.output.fileExtension)
            }
            if tool == .translate, case .translate(let spec)? = request.parameters {
                plan.suffix = spec.targetName
                plan.fileExtension = Translator.outputExtension(for: file)
                plan.format = plan.fileExtension.flatMap { ext in OutputFormat.allCases.first { $0.fileExtension == ext } }
            }
        case .recipe(let recipe):
            plan.suffix = recipe.fileNameSuffix
            (plan.format, plan.fileExtension) = recipeOutput(recipe, for: file, options: options)
        case .open, .file:
            break  // opens a window, or done right away; never a job (ConversionEngine.prepare refuses it)
        }
        if file.kind == .archive, case .convert = request.action {
            plan.baseName = ArchiveTools.baseName(of: file.url)
        }
        // A copy for an email: in the email's own folder, named like the
        // original (the person getting it sees "IMG_1234.jpg").
        if let copy = request.emailCopy {
            plan.folder = copy.folder
            plan.folderNote = nil
            plan.suffix = ""
            if copy.asJPEG, file.kind == .image, plan.format == .heic || plan.format == nil {
                (plan.format, plan.fileExtension) = (.jpeg, OutputFormat.jpeg.fileExtension)
            }
        }
        return plan
    }

    static func firstByName(_ files: [SourceFile]) -> SourceFile {
        files.min { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending }!
    }

    /// What a tool writes: a format (nil when the container is kept as it
    /// is) and an extension (nil for a folder). Formats are kept whenever
    /// that makes sense.
    static func toolOutput(
        _ tool: ToolAction, for file: SourceFile,
        request: ConversionRequest? = nil, options: ConversionOptions = ConversionOptions()
    ) -> (OutputFormat?, String?) {
        let ext = file.url.pathExtension.lowercased()
        // A picture that moves stays what it is, so it keeps moving (a GIF
        // stays a GIF: Compress made it an animated HEIC, Size Limit a JPEG).
        if file.kind == .image, [.compress, .resize, .stripMetadata, .sizeLimit, .edit].contains(tool),
           request?.imageEdit.format == nil, file.isAnimated {
            if let format = file.format, [.gif, .webp, .png, .heic].contains(format) { return (format, ext) }
            return (.heic, OutputFormat.heic.fileExtension)  // a HEIC sequence (.heics)
        }
        switch (file.kind, tool) {
        case (_, .archive):
            return (.zip, OutputFormat.zip.fileExtension)
        case (_, .extract):
            return (nil, nil)  // a folder
        case (.image, .compress):
            // JPEG, HEIC and PNG stay what they are. Formats that can't get
            // smaller themselves (TIFF, BMP, camera RAW…) become HEIC.
            if let format = file.format, [.jpeg, .heic, .png].contains(format) { return (format, ext) }
            return (.heic, OutputFormat.heic.fileExtension)
        case (.image, .removeBackground):
            return (.png, OutputFormat.png.fileExtension)
        case (.image, .edit):
            let edit = request?.imageEdit ?? ImageEdit()
            let format = edit.outputFormat(for: file, hasAlpha: ImageConverter.hasAlpha(file.url))
            return (format, format == file.format ? ext : format.fileExtension)
        case (.image, .extractText), (.pdf, .extractText):
            return (nil, "txt")
        case (.image, .collage):
            var spec = CollageSpec()
            if case .collage(let chosen)? = request?.parameters { spec = chosen }
            let format: OutputFormat = spec.format == .jpeg && spec.background.alpha < 1 ? .png : spec.format
            return (format, format.fileExtension)
        case (.image, .editInfo):
            return (file.format, ext)  // same picture, new info
        case (.image, .sizeLimit):
            // JPEG and HEIC can shrink as they are; others become JPEG (HEIC
            // when parts are really see-through: HEIC keeps that, JPEG can't).
            if let format = file.format, [.jpeg, .heic].contains(format) { return (format, ext) }
            let format: OutputFormat = ImageConverter.hasTransparentPixels(file.url) ? .heic : .jpeg
            return (format, format.fileExtension)
        case (.image, _):
            if let format = file.format, [.png, .jpeg, .heic, .tiff, .gif].contains(format) { return (format, ext) }
            return (.png, OutputFormat.png.fileExtension)
        case (_, .visualize):
            return (.mp4, OutputFormat.mp4.fileExtension)
        case (.video, .compress), (.video, .sizeLimit):
            // HEVC keeps a see-through picture only in a QuickTime movie.
            if MovieTracks.hasSeeThroughPicture(file.url) { return (.mov, OutputFormat.mov.fileExtension) }
            return (.mp4, OutputFormat.mp4.fileExtension)
        case (.video, .extractAudio), (.audio, .compress), (.audio, .sizeLimit):
            return (.m4a, OutputFormat.m4a.fileExtension)
        case (.video, .saveFrame):
            return (.jpeg, OutputFormat.jpeg.fileExtension)
        case (.video, .editMedia), (.audio, .editMedia), (.audio, .normalize):
            if tool == .editMedia, request?.mediaEdit?.splits.isEmpty == false {
                return (nil, nil)  // a folder with a file for each piece
            }
            if tool == .editMedia, request?.mediaEdit?.isTrimOnly ?? true {
                return trimOutput(for: file, options: options)
            }
            return editedMediaOutput(for: file, options: options)
        case (.pdf, .split):
            return (.pdf, nil)  // a folder with one PDF per page
        case (.pdf, _):
            return (.pdf, OutputFormat.pdf.fileExtension)
        default:
            return (nil, ext)  // Strip Info, Mute and Edit Info keep the container
        }
    }

    /// What a custom action ends with, worked out step by step (the steps
    /// themselves may still decide otherwise; see `RecipeRunner.place`).
    static func recipeOutput(_ recipe: Recipe, for file: SourceFile, options: ConversionOptions) -> (OutputFormat?, String?) {
        var current = file
        var result: (OutputFormat?, String?) = (file.format, file.url.pathExtension.lowercased())
        for step in recipe.steps {
            let (action, parameters) = step.job
            switch action {
            case .convert(let format):
                result = (format, format.fileExtension)
            case .tool(let tool):
                var stepOptions = options
                if case .resize(let size) = step { stepOptions.resize = size }
                let request = ConversionRequest(file: current, action: action, parameters: parameters)
                let (format, ext) = toolOutput(tool, for: current, request: request, options: stepOptions)
                result = (format ?? result.0, ext)
            case .open, .recipe, .file:
                break
            }
            guard let ext = result.1 else { return result }  // a folder: nothing comes after it
            current = SourceFile(url: file.url.deletingLastPathComponent().appendingPathComponent("pinwheel-step.\(ext)"))
        }
        return result
    }

    /// A file with changed sound or picture keeps its container when macOS
    /// can write it (or, for audio such as MP3, ffmpeg); otherwise it
    /// becomes MOV (video) or M4A (audio).
    static func editedMediaOutput(for file: SourceFile, options: ConversionOptions) -> (OutputFormat?, String) {
        let ext = file.url.pathExtension.lowercased()
        if file.kind == .video {
            return ToolConverter.avVideoContainers[ext] != nil ? (nil, ext) : (.mov, OutputFormat.mov.fileExtension)
        }
        let native: Set<String> = ["m4a", "m4b", "wav", "aif", "aiff", "aifc", "caf", "flac"]
        if native.contains(ext) || options.ffmpegURL != nil { return (nil, ext) }
        return (.m4a, OutputFormat.m4a.fileExtension)
    }

    /// A trimmed file keeps its container when macOS (or ffmpeg) can cut it
    /// without re-encoding; otherwise it becomes MOV or M4A.
    static func trimOutput(for file: SourceFile, options: ConversionOptions) -> (OutputFormat?, String) {
        let ext = file.url.pathExtension.lowercased()
        let containers = file.kind == .video ? ToolConverter.avVideoContainers : ToolConverter.avAudioContainers
        if containers[ext] != nil || options.ffmpegURL != nil { return (nil, ext) }
        let fallback: OutputFormat = file.kind == .video ? .mov : .m4a
        return (fallback, fallback.fileExtension)
    }

    /// The chosen place, or the fallback folder (Downloads) with a note when
    /// that place can't be written to, e.g. a disk image or a read-only share.
    static func outputFolder(for source: URL, options: ConversionOptions) -> (URL, String?) {
        // A file dragged in from Photos, Mail or Safari was only lent to
        // Pinwheel (it sits in a hidden folder): what's made from it goes
        // in Downloads.
        let lent = ReceivedFiles.contains(source)
        let preferred: URL = switch options.saveLocation {
        case .nextToOriginal where lent: options.fallbackFolder
        case .nextToOriginal: source.deletingLastPathComponent()
        case .downloads: options.fallbackFolder
        case .folder(let folder): folder
        }
        if isWritableFolder(preferred) { return (preferred, nil) }
        let fallback = options.fallbackFolder.lastPathComponent
        let note = options.saveLocation == .nextToOriginal
            ? "Saved in \(fallback): the original's folder is read-only."
            : "Saved in \(fallback): the chosen folder can't be written to."
        return (options.fallbackFolder, note)
    }

    static func isWritableFolder(_ folder: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory)
            && isDirectory.boolValue
            && FileManager.default.isWritableFile(atPath: folder.path)
    }
}
