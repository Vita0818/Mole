//go:build darwin

package main

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
)

// Each GUI analyzer is a separate process. Observe the original traversal's
// failed reads instead of doing a second filesystem walk or treating zero as
// evidence that a directory was readable. CLI entrypoints leave this disabled.
type guiReadIssue struct {
	Path   string `json:"path"`
	Kind   string `json:"kind"`
	Detail string `json:"detail"`
}

type guiReadCoverage struct {
	enabled atomic.Bool
	mu      sync.Mutex
	issues  map[string]guiReadIssue
}

var guiCoverage guiReadCoverage

func guiCoverageActive() bool { return guiCoverage.enabled.Load() }

func guiReportReadError(path string, err error) {
	if !guiCoverageActive() || err == nil || errors.Is(err, context.Canceled) {
		return
	}
	kind := "io"
	switch {
	case os.IsPermission(err), strings.Contains(strings.ToLower(err.Error()), "permission denied"), strings.Contains(strings.ToLower(err.Error()), "operation not permitted"):
		kind = "permission"
	case os.IsNotExist(err):
		kind = "missing"
	case errors.Is(err, context.DeadlineExceeded):
		kind = "timeout"
	}
	guiCoverage.mu.Lock()
	defer guiCoverage.mu.Unlock()
	if guiCoverage.issues == nil {
		guiCoverage.issues = make(map[string]guiReadIssue)
	}
	path = filepath.Clean(path)
	if _, exists := guiCoverage.issues[path]; exists {
		return
	}
	detail := err.Error()
	if len(detail) > 1024 {
		detail = detail[:1024]
	}
	guiCoverage.issues[path] = guiReadIssue{Path: path, Kind: kind, Detail: detail}
}

func (c *guiReadCoverage) snapshot() ([]guiReadIssue, int) {
	c.mu.Lock()
	defer c.mu.Unlock()
	paths := make([]string, 0, len(c.issues))
	for path := range c.issues {
		paths = append(paths, path)
	}
	sort.Strings(paths)
	count := len(paths)
	if len(paths) > 200 {
		paths = paths[:200]
	}
	issues := make([]guiReadIssue, 0, len(paths))
	for _, path := range paths {
		issues = append(issues, c.issues[path])
	}
	return issues, count
}

type guiAnalysisOutput struct {
	jsonOutput
	CoverageChecked bool           `json:"coverage_checked"`
	ReadIssues      []guiReadIssue `json:"read_issues"`
	ReadIssueCount  int            `json:"read_issue_count"`
}
