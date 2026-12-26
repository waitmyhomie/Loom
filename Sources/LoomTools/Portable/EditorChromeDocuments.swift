import LoomCore

public enum LoomToolbarActionState: String, Equatable {
    case idle
    case running
    case passed
    case failed
    case disabled
}

public struct LoomEditorToolbarState: Equatable {
    public var run: LoomToolbarActionState = .idle
    public var test: LoomToolbarActionState = .idle
    public var build: LoomToolbarActionState = .idle
    public var export: LoomToolbarActionState = .idle
    public var install: LoomToolbarActionState = .disabled
    public var installTitle: String = "Install"
    public var testSummary: String = ""

    public init() {}

    func apply(to set: (String, Value) -> Void) {
        set("runState", .string(run.rawValue))
        set("testState", .string(test.rawValue))
        set("testBadge", .string(testSummary))
        set("buildState", .string(build.rawValue))
        set("exportState", .string(export.rawValue))
        set("installState", .string(install.rawValue))
        set("installTitle", .string(installTitle))
    }
}

enum EditorChromeDocuments {
    static let consentGate = #"""
    state title = ""
    state detail = ""

    VStack(spacing: 10, alignment: .center) {
        Spacer()
        ZStack(alignment: .center) {
            Circle().frame(width: 56, height: 56).fill(.orangeSoft)
            Image("lock.shield").frame(width: 26, height: 26).color(.orange)
        }.frame(width: 56, height: 56)
        Text(title).font(size: 15, weight: .semibold).color(.text).textAlign(.center).frame(maxWidth: 360).id("consent.title")
        Text(detail).font(size: 12).color(.secondary).textAlign(.center).lineLimit(6).frame(maxWidth: 360).id("consent.detail")
        Button {
            Text("Review Permissions").font(size: 13, weight: .semibold).color(.accentText).padding(h: 16, v: 7)
        }.onTap { emit("review") }
            .background(.accent)
            .cornerRadius(8)
            .cursor("pointingHand")
            .accessibility("Review Permissions", role: "button")
            .id("consent.review")
            .margin(top: 6)
        Spacer()
    }.fillWidth().fillHeight().padding(24).background(.editorBg)
    """#

    static let toolbar = #"""
    state leadingInset = 12
    state title = ""
    state subtitle = ""
    state dirty = false
    state trust = "user"
    state runState = "idle"
    state testState = "idle"
    state testBadge = ""
    state buildState = "idle"
    state exportState = "idle"
    state installState = "disabled"
    state installTitle = "Install"
    state showRevert = false
    state showLive = false
    state liveOn = false
    state minimapOn = false
    state libraryOn = false
    state showAssistant = true
    state assistantTip = "Ask the AI Assistant with Loom context (⌘K)"
    state assistantOn = false
    state panelOpen = true
    state focusOn = false

    func actionBg(s) = s == "running" ? "accentSoft" : (s == "passed" ? "greenSoft" : (s == "failed" ? "redSoft" : "surface"))
    func actionFg(s) = s == "running" ? "accent" : (s == "passed" ? "green" : (s == "failed" ? "red" : (s == "disabled" ? "muted" : "text")))
    func trustBg(t) = t == "app" ? "greenSoft" : (t == "user" ? "orangeSoft" : "redSoft")
    func trustFg(t) = t == "app" ? "green" : (t == "user" ? "orange" : "red")

    component IconToggle(icon, active, tip, label, action) {
        Button {
            ZStack {
                Image(icon).frame(width: 14, height: 14).color(active ? .accent : .secondary)
            }.frame(width: 28, height: 28)
        }.onTap { emit("action", action) }
            .background(active ? .accentSoft : .clear)
            .hoverColor(active ? .accentSoft : .surface)
            .cornerRadius(8)
            .cursor("pointingHand")
            .tooltip(tip)
            .accessibility(label, role: "button", help: tip)
            .id("tb.\(action)")
    }

    component ActionPill(icon, label, stateName, badge, tip, action) {
        Button {
            HStack(spacing: 5) {
                if stateName == "running" {
                    Spinner().frame(width: 11, height: 11)
                } else {
                    Image(icon).frame(width: 11, height: 11).color(actionFg(stateName))
                }
                Text(label).font(size: 12, weight: .medium).color(actionFg(stateName))
                if badge != "" {
                    Text(badge).font(size: 10, weight: .semibold).monospaced("digits").color(actionFg(stateName))
                }
            }.padding(h: 9, v: 5)
        }.onTap { emit("action", action) }
            .background(actionBg(stateName))
            .hoverColor(.surfaceStrong)
            .cornerRadius(8)
            .disabled(stateName == "disabled")
            .opacity(stateName == "disabled" ? 0.50 : 1)
            .cursor("pointingHand")
            .tooltip(tip)
            .accessibility(label, role: "button", help: tip)
            .id("tb.\(action)")
    }

    HStack(spacing: 6) {
        if leadingInset > 12 {
            Rect().frame(width: leadingInset - 12, height: 1).fill(.clear)
        }
        HStack(spacing: 7) {
            Text(title).font(size: 13.5, weight: .semibold).color(.text).lineLimit(1).id("tb.title")
            if dirty {
                Circle().frame(width: 6, height: 6).fill(.accent).tooltip("Unsaved changes")
            }
            Text(trust).font(size: 10, weight: .semibold).color(trustFg(trust)).padding(h: 6, v: 2).background(trustBg(trust)).cornerRadius(5).id("tb.trust")
            Spacer()
        }.padding(h: 2, v: 0).grow(1)

        HStack(spacing: 5) {
            ActionPill(icon: "play.fill", label: "Run", stateName: runState, badge: "", tip: "Run preview or extension point", action: "run")
            ActionPill(icon: "checkmark.diamond", label: "Test", stateName: testState, badge: testBadge, tip: "Run tests (⌘R)", action: "test")
            ActionPill(icon: "hammer", label: "Build", stateName: buildState, badge: "", tip: "Build and validate", action: "build")
            ActionPill(icon: "square.and.arrow.up", label: "Export", stateName: exportState, badge: "", tip: "Export package or bytecode", action: "export")
            if installState != "disabled" {
                ActionPill(icon: "arrow.down.circle", label: installTitle, stateName: installState, badge: "", tip: "Install plugin or apply override (⌘S)", action: "install")
            }
        }

        Rect().frame(width: 1, height: 18).fill(.separator).padding(h: 2, v: 0)

        HStack(spacing: 2) {
            if showLive {
                Button {
                    HStack(spacing: 4) {
                        Circle().frame(width: 6, height: 6).fill(liveOn ? .green : .muted)
                        Text("Live").font(size: 11.5, weight: .medium).color(liveOn ? .green : .secondary)
                    }.padding(h: 8, v: 5)
                }.onTap { emit("action", "live") }
                    .background(liveOn ? .greenSoft : .clear)
                    .hoverColor(.surface)
                    .cornerRadius(8)
                    .cursor("pointingHand")
                    .tooltip("Apply every successful compile to the running screen")
                    .accessibility("Live reload", role: "button", value: liveOn ? "on" : "off")
                    .id("tb.live")
            }
            if showRevert {
                IconToggle(icon: "arrow.uturn.backward", active: false, tip: "Revert to bundled source", label: "Revert", action: "revert")
            }
            IconToggle(icon: "text.alignleft", active: false, tip: "Format code (⌃I)", label: "Format", action: "format")
            IconToggle(icon: "map", active: minimapOn, tip: "Toggle minimap", label: "Minimap", action: "minimap")
            IconToggle(icon: "books.vertical", active: libraryOn, tip: "Library browser (⌘⇧L)", label: "Library", action: "library")
            IconToggle(icon: "rectangle.bottomthird.inset.filled", active: panelOpen, tip: "Toggle bottom panel (⌘J)", label: "Bottom panel", action: "panel")
            IconToggle(icon: "arrow.up.left.and.arrow.down.right", active: focusOn, tip: "Focus mode (⌘⇧F)", label: "Focus mode", action: "focus")
            IconToggle(icon: "command", active: false, tip: "Command palette (⌘⇧P)", label: "Command palette", action: "palette")
            if showAssistant {
                Button {
                    ZStack {
                        Image("sparkles").frame(width: 14, height: 14).color(assistantOn ? .accentText : .accent)
                    }.frame(width: 28, height: 28)
                }.onTap { emit("action", "assistant") }
                    .background(assistantOn ? .accent : .accentSoft)
                    .hoverColor(assistantOn ? .accent : .surfaceStrong)
                    .cornerRadius(14)
                    .cursor("pointingHand")
                    .tooltip(assistantTip)
                    .accessibility("AI Assistant", role: "button", value: assistantOn ? "open" : "closed")
                    .id("tb.assistant")
            }
        }
    }.padding(h: 12, v: 0).fillWidth().fillHeight().background(.background)
    """#

    static let previewBar = #"""
    state inspecting = false
    state presetTitle = "Fit"
    state presetIcon = "arrow.up.left.and.arrow.down.right"
    state zoomLabel = "100%"
    state themes = ["Day", "Night"]
    state selectedTheme = 0
    state rtl = false
    state scaleLabel = "Auto"
    state localeLabel = "Sys"
    state boundsOn = false
    state perfOn = false
    state keysOn = false
    state hasScenarios = false
    state scenarioTitle = "Live state"
    state hasBreakpoints = false
    state breakpointLabel = ""

    component MiniToggle(icon, label, active, tip, action) {
        Button {
            HStack(spacing: 4) {
                if icon != "" {
                    Image(icon).frame(width: 11, height: 11).color(active ? .accent : .secondary)
                }
                if label != "" {
                    Text(label).font(size: 11, weight: active ? .semibold : .medium).color(active ? .accent : .secondary)
                }
            }.padding(h: 6, v: 3)
        }.onTap { emit("preview", action) }
            .background(active ? .accentSoft : .clear)
            .hoverColor(active ? .accentSoft : .surface)
            .cornerRadius(6)
            .cursor("pointingHand")
            .tooltip(tip)
            .accessibility(label != "" ? label : tip, role: "button", value: active ? "on" : "off", help: tip)
            .id("pv.\(action)")
    }

    HStack(spacing: 5) {
        MiniToggle(icon: "viewfinder", label: "Inspect", active: inspecting, tip: "Pick element in preview (or ⌥-click)", action: "inspect")

        Button {
            HStack(spacing: 4) {
                Image(presetIcon).frame(width: 11, height: 11).color(.secondary)
                Text(presetTitle).font(size: 11, weight: .medium).color(.text).lineLimit(1)
                Image("chevron.down").frame(width: 8, height: 8).color(.muted)
            }.padding(h: 7, v: 3)
        }.onTap { emit("preview", "presetMenu") }
            .background(.surface)
            .hoverColor(.surfaceStrong)
            .cornerRadius(6)
            .cursor("pointingHand")
            .tooltip("Device frame and viewport preset")
            .accessibility("Viewport preset", role: "button", value: presetTitle)
            .id("pv.preset")

        HStack(spacing: 1) {
            Button {
                ZStack {
                    Image("minus").frame(width: 10, height: 10).color(.secondary)
                }.frame(width: 20, height: 20)
            }.onTap { emit("preview", "zoomOut") }.hoverColor(.surfaceStrong).cornerRadius(5).cursor("pointingHand").tooltip("Zoom out (⌘-)").accessibility("Zoom out", role: "button").id("pv.zoomOut")
            Button {
                Text(zoomLabel).font(size: 10.5, weight: .medium).monospaced("digits").color(.text).padding(h: 5, v: 3)
            }.onTap { emit("preview", "zoomReset") }.hoverColor(.surfaceStrong).cornerRadius(5).cursor("pointingHand").tooltip("Reset zoom to 100% (⌘0)").accessibility("Zoom level", role: "button", value: zoomLabel).id("pv.zoomReset")
            Button {
                ZStack {
                    Image("plus").frame(width: 10, height: 10).color(.secondary)
                }.frame(width: 20, height: 20)
            }.onTap { emit("preview", "zoomIn") }.hoverColor(.surfaceStrong).cornerRadius(5).cursor("pointingHand").tooltip("Zoom in (⌘+)").accessibility("Zoom in", role: "button").id("pv.zoomIn")
        }.padding(1).background(.surface).cornerRadius(7)

        if count(themes) >= 2 {
            HStack(spacing: 1) {
                for name, idx in themes key name {
                    Button {
                        HStack(spacing: 3) {
                            if name == "Day" || name == "Light" {
                                Image("sun.max").frame(width: 10, height: 10).color(selectedTheme == idx ? .accentText : .secondary)
                            } else if name == "Night" || name == "Dark" {
                                Image("moon").frame(width: 10, height: 10).color(selectedTheme == idx ? .accentText : .secondary)
                            }
                            Text(name).font(size: 10.5, weight: selectedTheme == idx ? .semibold : .regular).color(selectedTheme == idx ? .accentText : .secondary)
                        }.padding(h: 6, v: 3)
                    }.onTap { emit("theme", idx) }
                        .background(selectedTheme == idx ? .accent : .clear)
                        .cornerRadius(5)
                        .cursor("pointingHand")
                        .accessibility("Theme \(name)", role: "button", value: selectedTheme == idx ? "selected" : "")
                        .id("pv.theme.\(idx)")
                }
            }.padding(2).background(.surface).cornerRadius(7)
        }

        Spacer()

        if hasScenarios {
            Button {
                HStack(spacing: 3) {
                    Text(scenarioTitle).font(size: 10.5, weight: .medium).color(.text).lineLimit(1)
                    Image("chevron.down").frame(width: 8, height: 8).color(.muted)
                }.padding(h: 6, v: 3)
            }.onTap { emit("preview", "scenarioMenu") }.background(.surface).hoverColor(.surfaceStrong).cornerRadius(6).cursor("pointingHand").tooltip("Preview scenario").id("pv.scenario")
        }

        MiniToggle(icon: "", label: "RTL", active: rtl, tip: "Toggle right-to-left layout", action: "rtl")
        MiniToggle(icon: "", label: scaleLabel, active: scaleLabel != "Auto", tip: "Cycle raster scale (Auto / 1× / 2× / 3×)", action: "scale")
        MiniToggle(icon: "globe", label: localeLabel, active: localeLabel != "Sys", tip: "Cycle preview locale", action: "locale")
        MiniToggle(icon: "slider.horizontal.3", label: "", active: boundsOn || perfOn || keysOn || breakpointLabel != "", tip: "Preview overlays and debugger options", action: "optionsMenu")
        MiniToggle(icon: "arrow.counterclockwise", label: "", active: false, tip: "Reset state", action: "reset")
    }.padding(h: 10, v: 0).fillWidth().fillHeight().background(.background)
    """#

    static let statusBar = #"""
    state errorCount = 0
    state warningCount = 0
    state statusSummary = "Ready"
    state compileMs = ""
    state renderMs = ""
    state nodeCount = 0
    state layerCount = 0
    state byteSize = ""
    state signature = ""
    state cursorPos = "Ln 1, Col 1"
    state fileName = ""
    state trust = "user"
    state isPlain = false

    func trustColor(t) = t == "app" ? "green" : (t == "user" ? "orange" : "red")

    HStack(spacing: 10) {
        Button {
            HStack(spacing: 6) {
                if errorCount > 0 {
                    HStack(spacing: 3) {
                        Image("xmark.circle.fill").frame(width: 11, height: 11).color(.red)
                        Text("\(errorCount)").font(size: 10.5, weight: .semibold).monospaced("digits").color(.red)
                    }
                }
                if warningCount > 0 {
                    HStack(spacing: 3) {
                        Image("exclamationmark.triangle.fill").frame(width: 11, height: 11).color(.orange)
                        Text("\(warningCount)").font(size: 10.5, weight: .semibold).monospaced("digits").color(.orange)
                    }
                }
                if errorCount == 0 && warningCount == 0 {
                    HStack(spacing: 4) {
                        Image("checkmark.circle.fill").frame(width: 11, height: 11).color(.green)
                        Text(statusSummary).font(size: 10.5, weight: .medium).color(.secondary).lineLimit(1)
                    }
                }
            }.padding(h: 6, v: 2)
        }.onTap { emit("status", "diagnostics") }
            .background(errorCount > 0 ? .redSoft : (warningCount > 0 ? .orangeSoft : .clear))
            .hoverColor(.surface)
            .cornerRadius(4)
            .cursor("pointingHand")
            .tooltip("Click to inspect diagnostics and jump to error")
            .accessibility("Diagnostics status", role: "button", value: "\(errorCount) errors, \(warningCount) warnings")
            .id("st.diagnostics")

        if !isPlain && compileMs != "" {
            HStack(spacing: 8) {
                Text("compile \(compileMs)").font(size: 10.5).monospaced("digits").color(.secondary)
                Text("render \(renderMs)").font(size: 10.5).monospaced("digits").color(.secondary)
                Text("\(nodeCount) nodes · \(layerCount) layers").font(size: 10.5).monospaced("digits").color(.muted)
                if byteSize != "" {
                    Text(byteSize).font(size: 10.5).monospaced("digits").color(.muted)
                }
            }
        }

        Spacer()

        if signature != "" {
            Text(signature).font(size: 10.5).monospaced().color(.secondary).lineLimit(1).id("st.signature")
        }

        Text(cursorPos).font(size: 10.5).monospaced("digits").color(.secondary).id("st.cursor")

        if fileName != "" {
            Text(fileName).font(size: 10.5, weight: .medium).color(.secondary).lineLimit(1).id("st.file")
        }

        HStack(spacing: 4) {
            Circle().frame(width: 5, height: 5).fill(trustColor(trust))
            Text(trust).font(size: 10, weight: .semibold).color(trustColor(trust))
        }.padding(h: 5, v: 1).background(.surface).cornerRadius(4).tooltip("Document trust level: \(trust)").id("st.trust")
    }.padding(h: 10, v: 0).fillWidth().fillHeight().background(.background)
    """#

    static let bottomHeader = #"""
    state selected = "state"
    state errorCount = 0
    state warningCount = 0
    state eventCount = 0
    state testStatus = ""
    state extraToolTitle = ""
    state showMoreTools = true

    component TabPill(id, label, icon, badge, badgeColor) {
        Button {
            HStack(spacing: 4) {
                Image(icon).frame(width: 11, height: 11).color(selected == id ? .accent : .secondary)
                Text(label).font(size: 11.5, weight: selected == id ? .semibold : .medium).color(selected == id ? .text : .secondary)
                if badge != "" {
                    Text(badge).font(size: 9.5, weight: .semibold).monospaced("digits").color(badgeColor == "red" ? .red : (badgeColor == "orange" ? .orange : (badgeColor == "green" ? .green : .secondary)))
                        .padding(h: 4, v: 1)
                        .background(badgeColor == "red" ? .redSoft : (badgeColor == "orange" ? .orangeSoft : (badgeColor == "green" ? .greenSoft : .surface)))
                        .cornerRadius(4)
                }
            }.padding(h: 8, v: 4)
        }.onTap { emit("tab", id) }
            .background(selected == id ? .accentSoft : .clear)
            .hoverColor(selected == id ? .accentSoft : .surface)
            .cornerRadius(7)
            .cursor("pointingHand")
            .accessibility("\(label) tab", role: "button", value: selected == id ? "selected" : "")
            .id("bp.\(id)")
    }

    HStack(spacing: 3) {
        TabPill(id: "state", label: "State", icon: "slider.horizontal.3", badge: "", badgeColor: "")
        TabPill(id: "events", label: "Events", icon: "bolt", badge: eventCount > 0 ? "\(eventCount)" : "", badgeColor: "")
        TabPill(id: "tree", label: "Tree", icon: "list.bullet.indent", badge: "", badgeColor: "")
        TabPill(id: "journal", label: "Journal", icon: "text.alignleft", badge: "", badgeColor: "")
        TabPill(id: "profile", label: "Profile", icon: "gauge.medium", badge: "", badgeColor: "")
        TabPill(id: "bytecode", label: "Bytecode", icon: "cpu", badge: "", badgeColor: "")
        TabPill(id: "tests", label: "Tests", icon: "checkmark.diamond", badge: testStatus, badgeColor: testStatus == "FAIL" ? "red" : (testStatus == "PASS" ? "green" : ""))
        TabPill(id: "diagnostics", label: "Diagnostics", icon: "exclamationmark.triangle", badge: errorCount > 0 ? "\(errorCount)" : (warningCount > 0 ? "\(warningCount)" : ""), badgeColor: errorCount > 0 ? "red" : (warningCount > 0 ? "orange" : ""))
        if showMoreTools {
            Button {
                HStack(spacing: 4) {
                    Image("ellipsis.circle").frame(width: 11, height: 11).color(extraToolTitle != "" ? .accent : .secondary)
                    Text(extraToolTitle != "" ? extraToolTitle : "Tools").font(size: 11.5, weight: extraToolTitle != "" ? .semibold : .medium).color(extraToolTitle != "" ? .accent : .secondary)
                    Image("chevron.down").frame(width: 8, height: 8).color(.muted)
                }.padding(h: 7, v: 4)
            }.onTap { emit("more", "") }
                .background(extraToolTitle != "" ? .accentSoft : .clear)
                .hoverColor(.surface)
                .cornerRadius(7)
                .cursor("pointingHand")
                .tooltip("Properties, Preview settings, Accessibility, Live store, Sources, Timers, Snapshots, Replay, Agent console")
                .accessibility("More developer tools", role: "button")
                .id("bp.more")
        }
        Spacer()
        Button {
            ZStack {
                Image("chevron.down").frame(width: 11, height: 11).color(.secondary)
            }.frame(width: 24, height: 22)
        }.onTap { emit("collapse", "") }
            .hoverColor(.surface)
            .cornerRadius(6)
            .cursor("pointingHand")
            .tooltip("Hide bottom panel (⌘J)")
            .accessibility("Hide bottom panel", role: "button")
            .id("bp.collapse")
    }.padding(h: 8, v: 0).fillWidth().fillHeight().background(.background)
    """#

    static let diagnosticsList = #"""
    state items = []

    VStack(spacing: 0, alignment: .leading) {
        if count(items) == 0 {
            VStack(spacing: 6, alignment: .center) {
                Spacer()
                Image("checkmark.seal.fill").frame(width: 24, height: 24).color(.green)
                Text("No compiler issues").font(size: 13, weight: .semibold).color(.text)
                Text("Your Loom document compiled cleanly with zero errors or warnings.").font(size: 11.5).color(.secondary)
                Spacer()
            }.fillWidth().fillHeight()
        } else {
            ScrollView {
                VStack(spacing: 4, alignment: .leading) {
                    for item in items key item.index {
                        HStack(spacing: 8) {
                            Image(item.isError ? "xmark.circle.fill" : "exclamationmark.triangle.fill")
                                .frame(width: 13, height: 13)
                                .color(item.isError ? .red : .orange)
                            if item.location != "" {
                                Text(item.location).font(size: 10.5, weight: .semibold).monospaced("digits")
                                    .color(item.isError ? .red : .orange)
                                    .padding(h: 6, v: 2)
                                    .background(item.isError ? .redSoft : .orangeSoft)
                                    .cornerRadius(4)
                            }
                            Text(item.message).font(size: 11.5).color(.text).lineLimit(2).grow(1)
                            if item.hasQuickFix {
                                Button {
                                    Text("Quick Fix").font(size: 11, weight: .semibold).color(.accentText).padding(h: 8, v: 3)
                                }.onTap { emit("quickfix", item.index) }
                                    .background(.accent)
                                    .cornerRadius(6)
                                    .cursor("pointingHand")
                                    .id("diag.fix.\(item.index)")
                            }
                        }.padding(h: 10, v: 7)
                            .fillWidth()
                            .background(.card)
                            .hoverColor(.surface)
                            .cornerRadius(8)
                            .border(.separator, 1)
                            .cursor("pointingHand")
                            .onTap { emit("jump", item.index) }
                            .id("diag.row.\(item.index)")
                    }
                }.padding(8).fillWidth()
            }.fillWidth().fillHeight()
        }
    }.fillWidth().fillHeight().background(.editorBg)
    """#

    static let testsList = #"""
    state running = false
    state summary = ""
    state items = []
    state hasFailures = false
    state hint = "Press ⌘R or click Run Tests to verify this document and its assertions."

    VStack(spacing: 0, alignment: .leading) {
        HStack(spacing: 8) {
            Button {
                HStack(spacing: 5) {
                    if running {
                        Spinner().frame(width: 11, height: 11)
                    } else {
                        Image("play.fill").frame(width: 10, height: 10).color(.accentText)
                    }
                    Text(running ? "Running…" : "Run Tests").font(size: 11.5, weight: .semibold).color(.accentText)
                }.padding(h: 10, v: 4)
            }.onTap { emit("run", "") }
                .background(.accent)
                .cornerRadius(7)
                .disabled(running)
                .cursor("pointingHand")
                .id("tests.run")
            if hasFailures {
                Button {
                    HStack(spacing: 5) {
                        Image("sparkles").frame(width: 11, height: 11).color(.accent)
                        Text("Fix with AI").font(size: 11.5, weight: .semibold).color(.accent)
                    }.padding(h: 9, v: 4)
                }.onTap { emit("fix", "") }
                    .background(.accentSoft)
                    .hoverColor(.surfaceStrong)
                    .cornerRadius(7)
                    .disabled(running)
                    .cursor("pointingHand")
                    .id("tests.fix")
            }
            if summary != "" {
                Text(summary).font(size: 11.5, weight: .medium).color(.secondary).lineLimit(1)
            }
            Spacer()
            Text("⌘R").font(size: 10.5, weight: .medium).monospaced().color(.muted).padding(h: 5, v: 2).background(.surface).cornerRadius(4)
        }.padding(h: 10, v: 7).fillWidth().background(.background)
        Divider()
        if count(items) == 0 {
            VStack(spacing: 6, alignment: .center) {
                Spacer()
                Image("checkmark.diamond").frame(width: 24, height: 24).color(.secondary)
                Text("No test results yet").font(size: 13, weight: .semibold).color(.text)
                Text(hint).font(size: 11.5).color(.secondary)
                Spacer()
            }.fillWidth().fillHeight()
        } else {
            ScrollView {
                VStack(spacing: 6, alignment: .leading) {
                    for item in items key item.index {
                        VStack(spacing: 3, alignment: .leading) {
                            HStack(spacing: 7) {
                                Image(item.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .frame(width: 13, height: 13)
                                    .color(item.passed ? .green : .red)
                                Text(item.name).font(size: 12, weight: .medium).color(.text).grow(1)
                                if item.location != "" {
                                    Text(item.location).font(size: 10.5).monospaced("digits").color(.secondary)
                                }
                                if !item.passed {
                                    Button {
                                        HStack(spacing: 4) {
                                            Image("sparkles").frame(width: 10, height: 10).color(.accent)
                                            Text("Ask AI").font(size: 10.5, weight: .semibold).color(.accent)
                                        }.padding(h: 7, v: 2)
                                    }.onTap { emit("fixRow", item.index) }
                                        .background(.accentSoft)
                                        .cornerRadius(5)
                                        .cursor("pointingHand")
                                        .id("tests.fix.\(item.index)")
                                }
                            }.fillWidth()
                            if item.error != "" {
                                Text(item.error).font(size: 11).monospaced().color(.red).lineLimit(4).fillWidth()
                            }
                        }.padding(h: 10, v: 7).fillWidth().background(.card).cornerRadius(8).border(.separator, 1).id("tests.row.\(item.index)")
                    }
                }.padding(8).fillWidth()
            }.fillWidth().fillHeight()
        }
    }.fillWidth().fillHeight().background(.editorBg)
    """#

    static let tabsBar = #"""
    state tabs = []
    state activeIndex = -1

    HStack(spacing: 3) {
        for tab in tabs key tab.index {
            HStack(spacing: 6) {
                Image(tab.icon).frame(width: 11, height: 11).color(tab.index == activeIndex ? .accent : .secondary)
                Text(tab.title).font(size: 11.5, weight: tab.index == activeIndex ? .semibold : .regular).color(tab.index == activeIndex ? .text : .secondary).lineLimit(1)
                if tab.dirty {
                    Circle().frame(width: 5, height: 5).fill(.accent)
                }
                Button {
                    ZStack {
                        Image("xmark").frame(width: 8, height: 8).color(.muted)
                    }.frame(width: 16, height: 16)
                }.onTap { emit("close", tab.index) }
                    .hoverColor(.surfaceStrong)
                    .cornerRadius(4)
                    .cursor("pointingHand")
                    .accessibility("Close \(tab.title)", role: "button")
                    .id("tab.close.\(tab.index)")
            }.padding(h: 10, v: 4)
                .background(tab.index == activeIndex ? .surface : .clear)
                .hoverColor(tab.index == activeIndex ? .surface : .surface)
                .cornerRadius(7)
                .cursor("pointingHand")
                .onTap { emit("select", tab.index) }
                .accessibility(tab.title, role: "button", value: tab.index == activeIndex ? "selected" : "")
                .id("tab.item.\(tab.index)")
        }
        Spacer()
    }.padding(h: 10, v: 3).fillWidth().fillHeight().background(.background)
    """#

    static let paletteList = #"""
    state items = []
    state selectedIndex = 0
    state emptyTitle = "No matches"
    state emptyHint = "Try another search query."

    VStack(spacing: 0, alignment: .leading) {
        if count(items) == 0 {
            VStack(spacing: 5, alignment: .center) {
                Spacer()
                Image("magnifyingglass").frame(width: 22, height: 22).color(.muted)
                Text(emptyTitle).font(size: 13, weight: .semibold).color(.text)
                Text(emptyHint).font(size: 11.5).color(.secondary)
                Spacer()
            }.fillWidth().fillHeight()
        } else {
            ScrollView {
                VStack(spacing: 2, alignment: .leading) {
                    for item, idx in items key item.id {
                        HStack(spacing: 9) {
                            Image(item.icon).frame(width: 14, height: 14).color(idx == selectedIndex ? .accentText : .accent)
                            VStack(spacing: 1, alignment: .leading) {
                                Text(item.title).font(size: 12.5, weight: .medium).color(idx == selectedIndex ? .accentText : .text).lineLimit(1)
                                if item.subtitle != "" {
                                    Text(item.subtitle).font(size: 10.5).color(idx == selectedIndex ? .accentText : .secondary).opacity(idx == selectedIndex ? 0.85 : 1).lineLimit(1)
                                }
                            }.grow(1)
                            if item.shortcut != "" {
                                Text(item.shortcut).font(size: 10.5, weight: .medium).monospaced()
                                    .color(idx == selectedIndex ? .accentText : .secondary)
                                    .padding(h: 6, v: 2)
                                    .background(idx == selectedIndex ? .overlay : .surface)
                                    .cornerRadius(4)
                            }
                        }.padding(h: 10, v: 6)
                            .fillWidth()
                            .background(idx == selectedIndex ? .listSelection : .clear)
                            .hoverColor(idx == selectedIndex ? .listSelection : .surface)
                            .cornerRadius(9)
                            .cursor("pointingHand")
                            .onTap { emit("pick", idx) }
                            .id("pal.\(idx)")
                    }
                }.padding(6).fillWidth()
            }.fillWidth().fillHeight()
        }
    }.fillWidth().fillHeight().background(.clear)
    """#
}
