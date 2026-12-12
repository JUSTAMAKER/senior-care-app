package middleware

import (
	"crypto/subtle"
	"github.com/gin-gonic/gin"
	"net/http"
	"os"
)

// The robot ingestion key is server-side configuration, independent of app JWTs.
func RobotKey() gin.HandlerFunc {
	return func(c *gin.Context) {
		expected := os.Getenv("ROBOT_INGEST_KEY")
		if len(expected) < 24 {
			c.AbortWithStatusJSON(http.StatusServiceUnavailable, gin.H{"error": "로봇 수신 키 설정 필요"})
			return
		}
		if subtle.ConstantTimeCompare([]byte(c.GetHeader("X-Robot-Key")), []byte(expected)) != 1 {
			c.AbortWithStatusJSON(http.StatusUnauthorized, gin.H{"error": "로봇 인증 실패"})
			return
		}
		c.Next()
	}
}
