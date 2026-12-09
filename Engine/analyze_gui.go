//go:build darwin

// GUI transport for the existing analyzer. No independent deletion policy.
package main

import (
    "crypto/sha256"
    "encoding/hex"
    "encoding/json"
    "fmt"
    "os"
    "path/filepath"
    "syscall"
    "time"
)

type guiTrashItem struct {
    Path string `json:"path"`
    Identity string `json:"identity"`
}
type guiTrashPlan struct {
    CreatedAt int64 `json:"created_at"`
    Items []guiTrashItem `json:"items"`
}

func guiTrashIdentity(path string) (string, error) {
    info, err := os.Lstat(path)
    if err != nil { return "", err }
    parent, err := filepath.EvalSymlinks(filepath.Dir(path))
    if err != nil { return "", err }
    parentInfo, err := os.Stat(parent)
    if err != nil { return "", err }
    s := info.Sys().(*syscall.Stat_t)
    p := parentInfo.Sys().(*syscall.Stat_t)
    raw := fmt.Sprintf("%d:%d:%d:%d:%d:%s:%d:%d", s.Dev, s.Ino, info.ModTime().UnixNano(), info.Size(), info.Mode(), parent, p.Dev, p.Ino)
    hash := sha256.Sum256([]byte(raw))
    return hex.EncodeToString(hash[:]), nil
}

func guiValidateTrashItems(items []guiTrashItem) error {
    if len(items) == 0 { return fmt.Errorf("no paths selected") }
    seen := map[string]bool{}
    for _, item := range items {
        if !filepath.IsAbs(item.Path) || seen[item.Path] { return fmt.Errorf("invalid or duplicate path") }
        seen[item.Path] = true
        if err := validateTrashTarget(item.Path); err != nil { return err }
        identity, err := guiTrashIdentity(item.Path)
        if err != nil { return err }
        if item.Identity != identity { return fmt.Errorf("path changed since preview: %s", item.Path) }
    }
    return nil
}

func guiTrashMain(args []string) error {
    if args[0] == "--gui-trash-preview" {
        plan := guiTrashPlan{CreatedAt: time.Now().Unix()}
        for _, path := range args[1:] {
            if err := validateTrashTarget(path); err != nil { return err }
            identity, err := guiTrashIdentity(path)
            if err != nil { return err }
            plan.Items = append(plan.Items, guiTrashItem{Path: path, Identity: identity})
        }
        if err := guiValidateTrashItems(plan.Items); err != nil { return err }
        return json.NewEncoder(os.Stdout).Encode(plan)
    }
    if len(args) != 3 || args[2] != "--confirmed" { return fmt.Errorf("explicit confirmation is required") }
    fi, err := os.Lstat(args[1])
    if err != nil { return err }
    if !fi.Mode().IsRegular() || fi.Mode().Perm() != 0600 || fi.Size() > 1048576 || fi.Sys().(*syscall.Stat_t).Uid != uint32(os.Getuid()) {
        return fmt.Errorf("invalid private selection file")
    }
    raw, err := os.ReadFile(args[1])
    if err != nil { return err }
    var plan guiTrashPlan
    if err := json.Unmarshal(raw, &plan); err != nil { return err }
    age := time.Now().Unix() - plan.CreatedAt
    if age < 0 || age > 600 { return fmt.Errorf("preview expired; scan again") }
    if err := guiValidateTrashItems(plan.Items); err != nil { return err }
    if os.Getenv("MOLE_TEST_NO_AUTH") == "1" || os.Getenv("MOLE_DRY_RUN") == "1" {
        return fmt.Errorf("trash execution disabled in verification mode")
    }
    // Use the CLI's exact multi-selection Trash implementation and invalidation.
    paths := make([]string, 0, len(plan.Items))
    for _, item := range plan.Items { paths = append(paths, item.Path) }
    result := deleteMultiplePathsCmd(paths, nil)().(deleteProgressMsg)
    for _, path := range result.removedPaths {
        invalidateCache(path)
        invalidateCache(filepath.Dir(path))
        fmt.Printf("Trashed: %s\n", path)
    }
    return result.err
}

func init() {
    if len(os.Args) < 2 || (os.Args[1] != "--gui-trash-preview" && os.Args[1] != "--gui-trash-run") { return }
    if err := guiTrashMain(os.Args[1:]); err != nil {
        fmt.Fprintln(os.Stderr, err)
        os.Exit(1)
    }
    os.Exit(0)
}
