package native

import (
	"strings"

	"github.com/liyuliang/meshimage/server/internal/control/migrator"
)

// objectFolderForVariant maps a media/upload variant to its namespace sub-folder.
func objectFolderForVariant(variant string) string {
	switch strings.ToLower(strings.TrimSpace(variant)) {
	case "thumb", "thumbnail", "thumb_sm", "thumb_md":
		return migrator.ObjectFolderThumbs
	default:
		return migrator.ObjectFolderOriginals
	}
}
