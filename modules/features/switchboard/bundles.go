package main

import "strings"

// Bundle mirrors one entry of `nix eval <repo>#bundles --json`: what
// "@<bundle>" in features.json stands for, by the list it stands in.
type Bundle struct {
	System   []string `json:"system"`
	User     []string `json:"user"`
	OnDemand []string `json:"onDemand"`
}

func (b Bundle) system() []string   { return b.System }
func (b Bundle) user() []string     { return b.User }
func (b Bundle) onDemand() []string { return b.OnDemand }

// eachList applies f to every list of the spec, with the matching bundle part.
func (s HostSpec) eachList(f func(list, before []string, part func(Bundle) []string) []string, before HostSpec) HostSpec {
	c := s.Clone()
	c.System = f(s.System, before.System, Bundle.system)
	for u, l := range s.Users {
		c.Users[u] = f(l, before.Users[u], Bundle.user)
	}
	c.OnDemand = f(s.OnDemand, before.OnDemand, Bundle.onDemand)
	return c
}

// Expand replaces every "@<bundle>" by its features; the grid shows and
// toggles features only. An unknown bundle stays as it is, so nothing is lost.
func (s HostSpec) Expand(bundles map[string]Bundle) HostSpec {
	return s.eachList(func(list, _ []string, part func(Bundle) []string) []string {
		var out []string
		for _, name := range list {
			names := []string{name}
			if b, ok := bundles[strings.TrimPrefix(name, "@")]; ok && strings.HasPrefix(name, "@") {
				names = part(b)
			}
			for _, n := range names {
				if !contains(out, n) {
					out = append(out, n)
				}
			}
		}
		return out
	}, s)
}

// Collapse is the way back to the file: a bundle that `file` used and that is
// still complete is written as "@<bundle>" again. One that lost a feature is
// written out, because the loader has no way to say "this bundle except X".
func (s HostSpec) Collapse(bundles map[string]Bundle, file HostSpec) HostSpec {
	return s.eachList(func(list, before []string, part func(Bundle) []string) []string {
		var out []string
		covered := map[string]bool{}
		for _, name := range before {
			b, ok := bundles[strings.TrimPrefix(name, "@")]
			if !ok || !strings.HasPrefix(name, "@") {
				continue
			}
			complete := true
			for _, n := range part(b) {
				complete = complete && contains(list, n)
			}
			if complete {
				out = append(out, name)
				for _, n := range part(b) {
					covered[n] = true
				}
			}
		}
		for _, n := range list {
			// Listed next to its bundle on purpose: leave it.
			if !covered[n] || contains(before, n) {
				out = append(out, n)
			}
		}
		return out
	}, file)
}
