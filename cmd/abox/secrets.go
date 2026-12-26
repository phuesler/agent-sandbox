package main

// Where secret values come from: a host file, or the desktop keyring (Secret
// Service, e.g. GNOME Keyring) as "keyring:NAME", the entry with attribute
// service=NAME (secret-tool lookup service NAME). The registry only stores the
// source, never the value.
//
// Separately, claude_login = "host" reuses the host's own Claude Code login.

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

const keyringPrefix = "keyring:"

// claude_login values: "host" sets claudeTokenVar in the sandbox to the host
// login's short-lived access token on every run; "sandbox" (default) leaves
// logging in to the user (/login inside claude).
var claudeLogins = []string{"host", "sandbox"}

const (
	claudeTokenVar  = "CLAUDE_CODE_OAUTH_TOKEN" // read by Claude Code
	claudeLoginMark = "user.abox.claude-login"  // instance config: "host" while abox manages the variable
)

// Long enough to type the password if the desktop asks to unlock the keyring,
// but bounded: without a desktop session (ssh) nobody can answer.
const keyringTimeout = 60 * time.Second

var keyringNameRe = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._-]*$`)

func keyringStoreCmd(name string) string {
	return fmt.Sprintf("secret-tool store --label='%s' service %s", name, name)
}

// validSecretSource checks the form only, not whether the secret exists.
func validSecretSource(src string) error {
	if name, ok := strings.CutPrefix(src, keyringPrefix); ok {
		if !keyringNameRe.MatchString(name) {
			return fmt.Errorf("invalid keyring name %q (letters, digits, '.', '_', '-')", name)
		}
		return nil
	}
	if !filepath.IsAbs(expandHome(src)) {
		return fmt.Errorf("%q must be an absolute path, start with ~/, or be keyring:NAME", src)
	}
	return nil
}

// readSecret returns the value behind a source, without trailing newlines.
func readSecret(src string) (string, error) {
	var data []byte
	var err error
	if name, ok := strings.CutPrefix(src, keyringPrefix); ok {
		if err := validSecretSource(src); err != nil {
			return "", err
		}
		data, err = keyringLookup(name)
	} else {
		data, err = os.ReadFile(expandHome(src))
	}
	if err != nil {
		return "", fmt.Errorf("cannot read %s: %w", src, err)
	}
	return strings.TrimRight(strings.ReplaceAll(string(data), "\r", ""), "\n"), nil
}

func keyringLookup(name string) ([]byte, error) {
	ctx, cancel := context.WithTimeout(context.Background(), keyringTimeout)
	defer cancel()
	var errb strings.Builder
	cmd := exec.CommandContext(ctx, "secret-tool", "lookup", "service", name)
	cmd.Stderr = &errb
	out, err := cmd.Output()
	msg := strings.TrimSpace(errb.String())
	switch {
	case errors.Is(err, exec.ErrNotFound):
		return nil, fmt.Errorf("secret-tool is not installed (sudo apt install libsecret-tools)")
	case ctx.Err() != nil:
		return nil, fmt.Errorf("no answer from the keyring after %s (locked, or no desktop session?)", keyringTimeout)
	case err != nil && msg != "":
		return nil, fmt.Errorf("%s", msg)
	case err != nil || len(out) == 0:
		return nil, fmt.Errorf("not in the keyring; store it with: %s", keyringStoreCmd(name))
	}
	return out, nil
}

// hostClaudeToken reads the access token of the host's Claude Code login. The
// refresh token next to it must never leave the host: it can renew the login,
// and using it in a sandbox could log the host out.
func hostClaudeToken(now time.Time) (string, time.Time, error) {
	dir := os.Getenv("CLAUDE_CONFIG_DIR")
	if dir == "" {
		dir = expandHome("~/.claude")
	}
	none := time.Time{}
	data, err := os.ReadFile(filepath.Join(dir, ".credentials.json"))
	if err != nil {
		return "", none, fmt.Errorf("no Claude login on the host (run `claude` there and use /login): %w", err)
	}
	var c struct {
		OAuth struct {
			AccessToken string `json:"accessToken"`
			ExpiresAt   int64  `json:"expiresAt"` // milliseconds
		} `json:"claudeAiOauth"`
	}
	if err := json.Unmarshal(data, &c); err != nil || c.OAuth.AccessToken == "" {
		return "", none, fmt.Errorf("no Claude subscription login in %s (run `claude` on the host and use /login)", dir)
	}
	exp := time.UnixMilli(c.OAuth.ExpiresAt)
	if !exp.After(now) {
		return "", exp, fmt.Errorf("the host's Claude login expired at %s; send a message in `claude` on the host to renew it, then retry",
			exp.Local().Format("2006-01-02 15:04"))
	}
	return c.OAuth.AccessToken, exp, nil
}

// claudeLoginOf returns how claude logs in (project > defaults > sandbox).
func (a *App) claudeLoginOf(name string) string {
	if pr := a.reg.Projects[name]; pr != nil && pr.ClaudeLogin != "" {
		return pr.ClaudeLogin
	}
	if a.reg.Defaults.ClaudeLogin != "" {
		return a.reg.Defaults.ClaudeLogin
	}
	return "sandbox"
}

// usesHostLogin: only projects with the claude agent get the token, and a
// Claude credential set explicitly with `abox secret set` wins.
func (a *App) usesHostLogin(name string) bool {
	secrets := a.reg.Projects[name].Secrets
	return a.claudeLoginOf(name) == "host" && contains(a.agentsOf(name), "claude") &&
		secrets[claudeTokenVar] == "" && secrets["ANTHROPIC_API_KEY"] == ""
}

// syncClaudeLogin pushes the host's current access token, or removes the one
// pushed earlier if the project no longer uses the host login.
func (a *App) syncClaudeLogin(name string, inst Instance) error {
	if !a.usesHostLogin(name) {
		if !inst.HostLogin {
			return nil
		}
		if a.reg.Projects[name].Secrets[claudeTokenVar] == "" { // else already overwritten by that secret
			if err := a.env.secretErase(name, claudeTokenVar); err != nil {
				return err
			}
			info("removed the host's Claude login from '%s'", name)
		}
		return incusQuiet("config", "unset", name, claudeLoginMark)
	}
	tok, exp, err := hostClaudeToken(time.Now())
	if err != nil {
		return err
	}
	if !inst.HostLogin {
		if err := incusQuiet("config", "set", name, claudeLoginMark+"=host"); err != nil {
			return err
		}
	}
	if err := a.env.secretPush(name, claudeTokenVar, tok); err != nil {
		return err
	}
	info("using the host's Claude login, valid until %s", exp.Local().Format("Mon 15:04"))
	return nil
}
