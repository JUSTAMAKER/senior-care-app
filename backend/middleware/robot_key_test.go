package middleware

import (
	"github.com/gin-gonic/gin"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestRobotKey(t *testing.T) {
	gin.SetMode(gin.TestMode)
	key := strings.Repeat("k", 32)
	for _, tc := range []struct {
		configured, provided string
		status               int
	}{
		{"", "", 503}, {key, "", 401}, {key, "wrong", 401}, {key, key, 204},
	} {
		t.Setenv("ROBOT_INGEST_KEY", tc.configured)
		r := gin.New()
		r.POST("/events/fall", RobotKey(), func(c *gin.Context) { c.Status(204) })
		req := httptest.NewRequest(http.MethodPost, "/events/fall", nil)
		req.Header.Set("X-Robot-Key", tc.provided)
		w := httptest.NewRecorder()
		r.ServeHTTP(w, req)
		if w.Code != tc.status {
			t.Fatalf("got %d, want %d", w.Code, tc.status)
		}
	}
}
