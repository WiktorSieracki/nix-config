package main

import (
	"reflect"
	"testing"
)

func TestBundles(t *testing.T) {
	bundles := map[string]Bundle{
		"base":      {System: []string{"nix", "sops"}, User: []string{"fish", "git"}},
		"catalogue": {User: []string{"lmms"}, OnDemand: []string{"lmms"}},
	}
	file := HostSpec{
		System:   []string{"@base", "docker"},
		Users:    map[string][]string{"wiktor": {"@base", "@catalogue", "git", "vscode"}, "work": {"fish"}},
		OnDemand: []string{"@catalogue"},
	}
	full := file.Expand(bundles)
	want := HostSpec{
		System:   []string{"nix", "sops", "docker"},
		Users:    map[string][]string{"wiktor": {"fish", "git", "lmms", "vscode"}, "work": {"fish"}},
		OnDemand: []string{"lmms"},
	}
	if !SpecEqual(full, want) {
		t.Fatalf("Expand = %+v, want %+v", full, want)
	}

	// Nothing changed: the file comes back as it was.
	if got := full.Collapse(bundles, file); !SpecEqual(got, file) {
		t.Errorf("Collapse without edits = %+v, want %+v", got, file)
	}

	// A new feature goes next to the bundles.
	added := full.Clone()
	added.System = append(added.System, "java")
	if got := added.Collapse(bundles, file).System; !reflect.DeepEqual(got, []string{"@base", "docker", "java"}) {
		t.Errorf("Collapse after adding = %v", got)
	}

	// A bundle that lost a feature is written out; the others stay.
	removed := full.Clone()
	removed.Users["wiktor"] = []string{"git", "lmms", "vscode"}
	got := removed.Collapse(bundles, file)
	if !reflect.DeepEqual(got.Users["wiktor"], []string{"@catalogue", "git", "vscode"}) {
		t.Errorf("Collapse after removing = %v", got.Users["wiktor"])
	}
	if !reflect.DeepEqual(got.System, file.System) {
		t.Errorf("another list changed: %v", got.System)
	}

	// Installed for good instead of on demand.
	full.ToggleOnDemand("lmms")
	if got := full.Collapse(bundles, file); len(got.OnDemand) != 0 || !contains(got.Users["wiktor"], "@catalogue") {
		t.Errorf("Collapse after leaving the on-demand list = %+v", got)
	}
}
