# AGENTS.md - Development Guide for kbdcmd

## Build/Test Commands

### CLI Tool
- `make build-cli` - Build release binary and install to ~/bin/kbdcmd
- `swift build --product kbdcmd` - Build CLI tool (debug, to .build/debug/kbdcmd)

### Experimental Mac agent
- `make agent` - Build the separate debug CLI at .build/debug/kbdcmd-agent
- `make agent-check` - Compile AgentKit only
- `make agent-test` - Run the isolated AgentKit tests without Core or macOS app access
- `make agent-smoke` - Run the fixture scenarios with deterministic rules
- `make agent-install` - Sign and install the agent and its data to ~/bin
- [Agent development guide](AgentDevelopment/README.md) - Runtime prompts, fixtures, and live testing

### Menu Bar App (macOS .app bundle)
- `make build` or `./bundle.sh` - Build .app bundle to .build/Kbdcmd.app (release; override with TARGET=debug)
- `make install` - Build and copy Kbdcmd.app to /Applications
- `make setup` - Install and open the app
- `swift build --product kbdcmd-app` - Build executable only (not full .app)

### Other
- `make reset-permissions` - Reset the app's Accessibility grant (never runs implicitly)
- `swift build` - Build all targets
- `swift build -c release` - Release build all targets
- `swift run kbdcmd-tests` - Run the Core regression suite

## Architecture

### Project Structure
The main app and CLI share Core. The experimental agent has its own targets.

1. **Core** (library) - Shared functionality
   - `Sources/Core/` - All shared code
   - KeyListener, Keybindings, WindowManager, ApplicationManager
   - OverlayManager (centralized overlay management), Snippets
   - AXInterface, AXSnapshot (accessibility tree snapshots)
   - Extensions for CGEventFlags, AXUIElement, Array

2. **Terminal** (executable) - CLI tool
   - `Sources/Terminal/` - CLI-specific code
   - `Kbdcmd.swift` - Main entry point using ArgumentParser
   - `Commands/` - CLI commands (daemon, open, cycle, snapshot, etc.)

3. **Desktop** (executable) - SwiftUI menu bar app
   - `Sources/Desktop/` - Desktop app code
   - `App.swift` - Main entry point with NSApplicationDelegate
   - Provides same functionality as daemon command via menu bar

4. **AgentCLI** (executable) - Standalone Mac agent
   - `Sources/AgentKit/` - Planning, policy, verification, and in-memory fixtures
   - `Sources/AgentMac/` - Native Mac tools built on Core and the on-device Apple planner
   - `Sources/AgentCLI/` - Commands, interactive approvals, and scenario runner

### Key Features
- macOS keyboard shortcut automation tool using Swift Package Manager
- Requires accessibility permissions to function (AXIsProcessTrusted)
- Uses Carbon/Cocoa frameworks for system integration and CGEvent for key simulation
- Core modules: KeyListener, Keybindings, WindowManager, Snippets
- Supports both CLI daemon and SwiftUI menu bar app interfaces

### Entry Points
- Terminal CLI: `Sources/Terminal/Kbdcmd.swift` - ArgumentParser-based CLI
- Desktop App: `Sources/Desktop/App.swift` - SwiftUI App with NSApplicationDelegate

## Code Style
- Swift/SwiftUI focused with latest language features
- Prioritize readability over performance
- No TODOs or placeholders in committed code
- Fully implement all functionality
- Use clear, descriptive naming
- Import statements: Foundation frameworks first (ApplicationServices, Cocoa, Carbon)
- Error handling: Check permissions early, graceful failure with user guidance
- Public API: All Core types/methods used by Terminal or Desktop must be marked `public`
