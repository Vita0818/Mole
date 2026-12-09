//go:build darwin

package main

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"sync/atomic"
	"time"

	tea "github.com/charmbracelet/bubbletea"
)

// Run the original analyzer model without its terminal renderer. The GUI
// receives snapshots; scanning, cache policy, progress and probes stay upstream.
type guiAnalysisFrame struct {
	Analysis      guiAnalysisOutput `json:"analysis"`
	Scanning      bool              `json:"scanning"`
	FilesScanned  int64             `json:"files_scanned"`
	DirsScanned   int64             `json:"dirs_scanned"`
	BytesScanned  int64             `json:"bytes_scanned"`
	CurrentPath   string            `json:"current_path"`
	Status        string            `json:"status"`
	SnapshotCount *int              `json:"snapshot_count,omitempty"`
	SnapshotFresh bool              `json:"snapshot_fresh"`
	Error         string            `json:"error,omitempty"`
}

type guiAnalysisStart struct{}
type guiAnalysisModel struct {
	engine          model
	encoder         *json.Encoder
	first           tea.Cmd
	snapshotPending bool
	lastEmit        time.Time
	failure         error
	fullEntries     []dirEntry
}

func (g *guiAnalysisModel) Init() tea.Cmd {
	return tea.Batch(g.first, func() tea.Msg { return guiAnalysisStart{} })
}
func (g *guiAnalysisModel) View() string { return "" }
func (g *guiAnalysisModel) Update(msg tea.Msg) (tea.Model, tea.Cmd) {
	switch v := msg.(type) {
	case localSnapshotMsg:
		g.snapshotPending = false
	case scanResultMsg:
		g.failure = v.err
	case liveScanStartMsg:
		g.failure = v.err
	case liveScanEventMsg:
		if v.kind == liveScanFailed {
			g.failure = v.err
		}
		if v.kind == liveScanComplete && g.engine.isCurrentLiveScan(v.id, v.path) {
			// The TUI truncates its completion message to 30 rows. Its live
			// model already has every measured row: retain them in transport,
			// matching the GUI's previous all-entries JSON view without rescanning.
			g.fullEntries = append([]dirEntry{}, g.engine.entriesAll...)
		}
	}
	updated, cmd := g.engine.Update(msg)
	g.engine = updated.(model)
	m := &g.engine
	scanning := m.scanning || m.overviewScanning || (m.inOverviewMode() && hasPendingOverviewEntries(m.entries)) || g.snapshotPending
	if g.failure != nil {
		scanning = false
		m.cancelLiveScan()
	}
	if !scanning || time.Since(g.lastEmit) >= 150*time.Millisecond {
		insightPaths := map[string]bool{}
		if m.inOverviewMode() {
			for _, entry := range createInsightEntries() {
				insightPaths[entry.Path] = true
			}
		}
		issues, issueCount := guiCoverage.snapshot()
		frame := guiAnalysisFrame{
			Analysis: guiAnalysisOutput{jsonOutput: jsonOutput{Path: m.path, Overview: m.inOverviewMode(),
				Entries:    jsonEntriesFromDirEntries(m.entries, m.inOverviewMode(), insightPaths),
				LargeFiles: jsonFileEntriesFromFileEntries(m.largeFiles), TotalSize: m.totalSize, TotalFiles: m.totalFiles},
				CoverageChecked: true, ReadIssues: issues, ReadIssueCount: issueCount},
			Scanning: scanning, FilesScanned: atomic.LoadInt64(m.filesScanned),
			DirsScanned: atomic.LoadInt64(m.dirsScanned), BytesScanned: atomic.LoadInt64(m.bytesScanned),
			Status: m.status, SnapshotFresh: m.localSnapshotFresh,
		}
		if g.fullEntries != nil {
			frame.Analysis.Entries = jsonEntriesFromDirEntries(g.fullEntries, false, nil)
		}
		if path, ok := m.currentPath.Load().(string); ok {
			frame.CurrentPath = path
		}
		if m.localSnapshotFresh {
			count := m.localSnapshotCount
			frame.SnapshotCount = &count
		}
		if g.failure != nil {
			frame.Error = g.failure.Error()
		}
		if err := g.encoder.Encode(frame); err != nil {
			g.failure = err
			m.cancelLiveScan()
			return g, tea.Quit
		}
		g.lastEmit = time.Now()
	}
	if !scanning {
		return g, tea.Quit
	}
	return g, cmd
}

func guiAnalysisMain(args []string) error {
	if len(args) < 1 || len(args) > 2 || (args[0] != "fresh" && args[0] != "cached") {
		return fmt.Errorf("invalid analysis request")
	}
	path, overview, err := resolveScanTarget("", args[1:])
	if err != nil {
		return err
	}
	if !overview {
		if err := validatePath(path); err != nil {
			return err
		}
	}
	guiCoverage.enabled.Store(true)
	m := newModel(path, overview)
	m.liveSortMode = liveSortContinuous
	g := &guiAnalysisModel{engine: m, encoder: json.NewEncoder(os.Stdout), snapshotPending: overview}
	if args[0] == "fresh" {
		updated, cmd := m.Update(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune{'r'}})
		g.engine, g.first = updated.(model), cmd
	} else if overview {
		g.first = m.Init()
	} else {
		// CLI root caches may contain only its top 30. The live entrypoint
		// enumerates all direct children while still reusing upstream subtree caches.
		g.first = tea.Batch(m.scanFreshCmd(path), tickCmd())
	}
	program := tea.NewProgram(g, tea.WithInput(nil), tea.WithOutput(io.Discard), tea.WithoutRenderer(), tea.WithoutSignalHandler())
	if _, err := program.Run(); err != nil {
		return err
	}
	return g.failure
}

func guiOpenMain(args []string) error {
	if len(args) < 2 || len(args) > 21 {
		return fmt.Errorf("select 1–20 paths")
	}
	for _, path := range args[1:] {
		if err := validatePath(path); err != nil {
			return err
		}
	}
	var firstError error
	for _, path := range args[1:] {
		if err := safeOpen(path, args[0] == "--gui-reveal"); err != nil {
			if firstError == nil {
				firstError = err
			}
			fmt.Fprintf(os.Stderr, "%s: %v\n", path, err)
		}
	}
	return firstError
}

func init() {
	if len(os.Args) < 2 {
		return
	}
	var err error
	switch os.Args[1] {
	case "--gui-analyze":
		err = guiAnalysisMain(os.Args[2:])
	case "--gui-open", "--gui-reveal":
		err = guiOpenMain(os.Args[1:])
	default:
		return
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	os.Exit(0)
}
