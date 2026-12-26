package hub

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"unicode/utf8"
)

type apiError struct {
	status int
	code   string
}

func (e apiError) Error() string { return e.code }

// Handler never redirects, and returns JSON for all errors, including bad routes.
func (h *Hub) Handler() http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("Content-Type", "application/json; charset=utf-8")
		result, err := h.route(w, r)
		if err != nil {
			var e apiError
			var tooLarge *http.MaxBytesError
			switch {
			case errors.As(err, &tooLarge):
				e = apiError{413, "too_large"}
			case errors.As(err, &e):
			default:
				slog.Error("hub request failed", "err", err)
				e = apiError{500, "storage_error"}
			}
			w.WriteHeader(e.status)
			result = map[string]string{"error": e.code}
		}
		if result != nil {
			_ = json.NewEncoder(w).Encode(result)
		}
	})
}

func (h *Hub) route(w http.ResponseWriter, r *http.Request) (any, error) {
	ctx := r.Context()
	route := r.Method + " " + r.URL.Path
	switch route {
	case "GET /v1/health":
		return map[string]bool{"ok": true}, nil
	case "POST /v1/pair":
		var req struct {
			Invite     string `json:"invite"`
			DeviceName string `json:"device_name"`
		}
		if err := readJSON(w, r, &req); err != nil {
			return nil, err
		}
		if !validText(req.DeviceName, 120, true) || req.Invite == "" {
			return nil, apiError{400, "invalid_pair"}
		}
		return h.pair(ctx, req.Invite, req.DeviceName)
	}
	device, err := h.authenticate(ctx, r.Header.Get("Authorization"))
	if err != nil {
		return nil, err
	}
	switch route {
	case "GET /v1/sync/status":
		var latest int64
		if err := h.db.QueryRowContext(ctx, "SELECT coalesce(max(seq),0) FROM changelog").Scan(&latest); err != nil {
			return nil, err
		}
		return map[string]any{"family_id": h.familyID, "epoch": h.epoch, "latest_seq": latest}, nil
	case "POST /v1/sync/operations":
		var op operation
		if err := readJSON(w, r, &op); err != nil {
			return nil, err
		}
		return h.create(ctx, device, op)
	case "GET /v1/sync/changes":
		q, err := url.ParseQuery(r.URL.RawQuery)
		if err != nil {
			return nil, apiError{400, "invalid_query"}
		}
		after, e1 := param(q, "after", 0)
		limit, e2 := param(q, "limit", 100)
		if e1 != nil || e2 != nil || after < 0 || limit < 1 || limit > 200 {
			return nil, apiError{400, "invalid_query"}
		}
		return h.changes(ctx, after, int(limit))
	}
	if hash, ok := strings.CutPrefix(r.URL.Path, "/v1/media/"); ok {
		if !validHash(hash) {
			return nil, apiError{400, "invalid_hash"}
		}
		switch r.Method {
		case "PUT":
			if err := h.putMedia(w, r, hash); err != nil {
				return nil, err
			}
			w.WriteHeader(http.StatusNoContent)
			return nil, nil
		case "GET":
			return nil, h.getMedia(w, r, hash)
		}
	}
	return nil, apiError{404, "not_found"}
}

func param(q url.Values, key string, fallback int64) (int64, error) {
	if !q.Has(key) {
		return fallback, nil
	}
	if len(q[key]) != 1 {
		return 0, apiError{400, "invalid_query"}
	}
	return strconv.ParseInt(q.Get(key), 10, 64)
}

func readJSON(w http.ResponseWriter, r *http.Request, out any) error {
	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, 64<<10))
	if err != nil {
		return err
	}
	// json.Valid checks the whole body, including trailing values.
	if !utf8.Valid(body) || !json.Valid(body) {
		return apiError{400, "invalid_json"}
	}
	dec := json.NewDecoder(bytes.NewReader(body))
	dec.DisallowUnknownFields()
	if err := dec.Decode(out); err != nil {
		return apiError{400, "invalid_json"}
	}
	return nil
}

func validText(value string, max int, required bool) bool {
	return utf8.RuneCountInString(value) <= max && !strings.ContainsRune(value, 0) &&
		(!required || strings.TrimSpace(value) != "")
}
