//go:build darwin

package main

import (
    "bytes"
    "encoding/json"
    "fmt"
    "testing"
)

func TestGUIOverviewWaitsForSnapshotProbe(t *testing.T) {
    for _, count := range []int{0, 3} {
        t.Run(fmt.Sprint(count), func(t *testing.T) {
            m := newModel(t.TempDir(), false)
            m.isOverview = true
            m.path = "/"
            m.scanning = false
            m.entries = nil
            var out bytes.Buffer
            g := &guiAnalysisModel{engine: m, encoder: json.NewEncoder(&out), snapshotPending: true}
            g.Update(guiAnalysisStart{})
            var progress guiAnalysisFrame
            if err := json.NewDecoder(&out).Decode(&progress); err != nil { t.Fatal(err) }
            if !progress.Scanning { t.Fatal("overview completed before the snapshot probe") }
            out.Reset()
            g.Update(localSnapshotMsg{count: count, probeID: m.snapshotProbeID})
            var final guiAnalysisFrame
            if err := json.NewDecoder(&out).Decode(&final); err != nil { t.Fatal(err) }
            if final.Scanning || !final.SnapshotFresh || final.SnapshotCount == nil || *final.SnapshotCount != count {
                t.Fatalf("wrong final snapshot state: %+v", final)
            }
        })
    }
}

func TestGUIAnalysisErrorNeverReportsSuccessfulCompletion(t *testing.T) {
    m := newModel(t.TempDir(), false)
    var out bytes.Buffer
    g := &guiAnalysisModel{engine: m, encoder: json.NewEncoder(&out)}
    g.Update(scanResultMsg{path: m.path, err: fmt.Errorf("fixture scan denied")})
    var frame guiAnalysisFrame
    if err := json.NewDecoder(&out).Decode(&frame); err != nil { t.Fatal(err) }
    if frame.Scanning || frame.Error != "fixture scan denied" || g.failure == nil { t.Fatalf("failure was lost: %+v", frame) }
}
