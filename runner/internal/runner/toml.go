package runner

import (
	"fmt"
	"strconv"
	"strings"
	"unicode/utf8"
)

// ParseFlatTOML parses a flat key = value TOML configuration file (used for deployee.toml).
// Numbers without decimal/exponent parse as int64; numbers with decimal/exponent parse as float64.
func ParseFlatTOML(raw string) (map[string]any, error) {
	out := make(map[string]any)
	lines := strings.Split(raw, "\n")
	for lineNo, line := range lines {
		trimmed := strings.TrimSpace(strings.TrimSuffix(line, "\r"))
		if trimmed == "" || strings.HasPrefix(trimmed, "#") {
			continue
		}
		if strings.HasPrefix(trimmed, "[") {
			return nil, fmt.Errorf("line %d: tables are not supported in deployee.toml", lineNo+1)
		}
		eq := strings.IndexByte(trimmed, '=')
		if eq <= 0 {
			return nil, fmt.Errorf("line %d: expected key = value", lineNo+1)
		}
		key := strings.TrimSpace(trimmed[:eq])
		if !isValidTOMLKey(key) {
			return nil, fmt.Errorf("line %d: invalid key %q", lineNo+1, key)
		}
		if _, exists := out[key]; exists {
			return nil, fmt.Errorf("line %d: duplicate key %q", lineNo+1, key)
		}
		valRaw := strings.TrimSpace(trimmed[eq+1:])
		val, err := parseTOMLValue(valRaw)
		if err != nil {
			return nil, fmt.Errorf("line %d: %w", lineNo+1, err)
		}
		out[key] = val
	}
	return out, nil
}

func isValidTOMLKey(key string) bool {
	if key == "" {
		return false
	}
	for i := 0; i < len(key); i++ {
		c := key[i]
		if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-') {
			return false
		}
	}
	return true
}

func parseTOMLValue(s string) (any, error) {
	if s == "" {
		return nil, fmt.Errorf("empty value")
	}
	if s[0] == '"' {
		return parseDoubleQuotedTOML(s)
	}
	if s[0] == '\'' {
		return parseSingleQuotedTOML(s)
	}
	// Strip inline comment outside quotes
	if idx := strings.IndexByte(s, '#'); idx >= 0 {
		s = strings.TrimSpace(s[:idx])
	}
	switch s {
	case "true":
		return true, nil
	case "false":
		return false, nil
	}
	cleanNum := strings.ReplaceAll(s, "_", "")
	if strings.ContainsAny(cleanNum, ".eE") {
		f, err := strconv.ParseFloat(cleanNum, 64)
		if err != nil {
			return nil, fmt.Errorf("invalid float %q", s)
		}
		return f, nil
	}
	i, err := strconv.ParseInt(cleanNum, 10, 64)
	if err != nil {
		return nil, fmt.Errorf("invalid value %q", s)
	}
	return i, nil
}

func parseDoubleQuotedTOML(s string) (string, error) {
	var b strings.Builder
	i := 1
	for i < len(s) {
		c := s[i]
		if c == '"' {
			rest := strings.TrimSpace(s[i+1:])
			if rest != "" && !strings.HasPrefix(rest, "#") {
				return "", fmt.Errorf("unexpected trailing characters after string")
			}
			return b.String(), nil
		}
		if c == '\\' {
			i++
			if i >= len(s) {
				return "", fmt.Errorf("unterminated escape sequence")
			}
			switch s[i] {
			case '"', '\\':
				b.WriteByte(s[i])
			case 'n':
				b.WriteByte('\n')
			case 'r':
				b.WriteByte('\r')
			case 't':
				b.WriteByte('\t')
			case 'b':
				b.WriteByte('\b')
			case 'f':
				b.WriteByte('\f')
			default:
				return "", fmt.Errorf("unsupported escape \\%c", s[i])
			}
			i++
			continue
		}
		r, size := utf8.DecodeRuneInString(s[i:])
		b.WriteRune(r)
		i += size
	}
	return "", fmt.Errorf("unterminated string")
}

func parseSingleQuotedTOML(s string) (string, error) {
	end := strings.IndexByte(s[1:], '\'')
	if end < 0 {
		return "", fmt.Errorf("unterminated literal string")
	}
	val := s[1 : 1+end]
	rest := strings.TrimSpace(s[1+end+1:])
	if rest != "" && !strings.HasPrefix(rest, "#") {
		return "", fmt.Errorf("unexpected trailing characters after literal string")
	}
	return val, nil
}
