package mobileapi

import "regexp"

var (
	bearerSecretRe = regexp.MustCompile(`(?i)(Bearer\s+)[A-Za-z0-9._~+/=-]{8,}`)
	githubTokenRe  = regexp.MustCompile(`\b(?:gh[pousr]_[A-Za-z0-9_]{10,}|github_pat_[A-Za-z0-9_]{10,})`)
	tunnelTokenRe  = regexp.MustCompile(`(?i)(TUNNEL_TOKEN=|--token[=\s]+)[A-Za-z0-9_=-]{12,}`)
)

// RedactSecrets scrubs Bearer credentials, GitHub tokens, and Cloudflare tunnel tokens from logs and errors.
func RedactSecrets(text string) string {
	if text == "" {
		return text
	}
	text = bearerSecretRe.ReplaceAllString(text, "${1}[REDACTED]")
	text = githubTokenRe.ReplaceAllString(text, "[REDACTED]")
	text = tunnelTokenRe.ReplaceAllString(text, "${1}[REDACTED]")
	return text
}
