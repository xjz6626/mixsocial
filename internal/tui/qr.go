package tui

import (
	"context"
	"fmt"
	"image"
	"image/color"
	"image/draw"

	"strings"

	"github.com/charmbracelet/lipgloss"
	"github.com/liyue201/goqr"
	"github.com/makiuchi-d/gozxing"
	zxingqrcode "github.com/makiuchi-d/gozxing/qrcode"
	qrcode "github.com/skip2/go-qrcode"
)

type qrImage struct {
	bitmap [][]bool
	raster image.Image
}

func renderQRCode(encoded []byte, maxWidth int, maxRows ...int) (string, error) {
	qr, err := decodeQR(context.Background(), encoded)
	if err != nil {
		return "", err
	}
	return qr.render(maxWidth, maxRows...)
}

func (qr qrImage) render(maxWidth int, maxRows ...int) (string, error) {
	if len(qr.bitmap) > 0 {
		return renderQRBitmap(qr.bitmap, maxWidth, maxRows...)
	}
	return renderRasterQRCode(qr.raster, maxWidth)
}

func decodeQR(ctx context.Context, encoded []byte) (qrImage, error) {
	img, err := decodeImageBytes(ctx, encoded)
	if err != nil {
		return qrImage{}, err
	}
	// Sidecars commonly return a 128px QR image without a quiet zone. Scaling
	// that raster to an arbitrary terminal width breaks module boundaries and
	// makes phone scanners unreliable. Decode the payload and regenerate the
	// exact module bitmap (including its four-module quiet zone) first.
	if payload := recognizeQRPayload(img); len(payload) > 0 {
		// A terminal rendering has perfect contrast but limited space. Low error
		// correction produces the smallest exact grid and is more reliable than
		// clipping a larger QR at the bottom of a normal terminal window.
		qr, encodeErr := qrcode.New(string(payload), qrcode.Low)
		if encodeErr == nil {
			return qrImage{bitmap: qr.Bitmap()}, nil
		}
	}
	return qrImage{raster: withWhiteBorder(img)}, nil
}

func recognizeQRPayload(img image.Image) []byte {
	for _, candidate := range []image.Image{img, withWhiteBorder(img)} {
		decoded, err := goqr.Recognize(candidate)
		if err == nil && len(decoded) > 0 && len(decoded[0].Payload) > 0 {
			return decoded[0].Payload
		}
		bitmap, bitmapErr := gozxing.NewBinaryBitmapFromImage(candidate)
		if bitmapErr != nil {
			continue
		}
		result, decodeErr := zxingqrcode.NewQRCodeReader().Decode(bitmap, nil)
		if decodeErr == nil && result != nil && result.GetText() != "" {
			return []byte(result.GetText())
		}
	}
	return nil
}

func withWhiteBorder(img image.Image) image.Image {
	bounds := img.Bounds()
	padding := max(8, max(bounds.Dx(), bounds.Dy())/12)
	padded := image.NewNRGBA(image.Rect(0, 0, bounds.Dx()+2*padding, bounds.Dy()+2*padding))
	draw.Draw(padded, padded.Bounds(), &image.Uniform{C: color.White}, image.Point{}, draw.Src)
	draw.Draw(padded, image.Rect(padding, padding, padding+bounds.Dx(), padding+bounds.Dy()), img, bounds.Min, draw.Src)
	return padded
}

func renderQRBitmap(bitmap [][]bool, maxWidth int, maxRows ...int) (string, error) {
	if len(bitmap) < 21 {
		return "", fmt.Errorf("二维码网格尺寸无效")
	}
	rowLimit := int(^uint(0) >> 1)
	if len(maxRows) > 0 {
		rowLimit = maxRows[0]
	}
	if (len(bitmap)+1)/2 > rowLimit {
		if (len(bitmap)+3)/4 <= rowLimit && (len(bitmap)+1)/2 <= maxWidth {
			return renderQRBraille(bitmap), nil
		}
		return "", fmt.Errorf("终端高度不足，需要至少 %d 行；请放大窗口", (len(bitmap)+3)/4+2)
	}
	if len(bitmap) > maxWidth {
		return "", fmt.Errorf("终端宽度不足，需要至少 %d 列", len(bitmap))
	}
	width := len(bitmap[0])
	if width != len(bitmap) {
		return "", fmt.Errorf("二维码网格尺寸无效")
	}
	isDark := func(x, y int) bool {
		return y >= 0 && y < len(bitmap) && x >= 0 && x < len(bitmap[y]) && bitmap[y][x]
	}
	return renderQRCells(width, len(bitmap), isDark), nil
}

func renderQRBraille(bitmap [][]bool) string {
	var output strings.Builder
	for y := 0; y < len(bitmap); y += 4 {
		output.WriteString("\x1b[30;47m")
		for x := 0; x < len(bitmap); x += 2 {
			var dots rune
			for dy := 0; dy < 4; dy++ {
				for dx := 0; dx < 2; dx++ {
					if y+dy >= len(bitmap) || x+dx >= len(bitmap[y+dy]) || !bitmap[y+dy][x+dx] {
						continue
					}
					bits := [4][2]rune{{1, 8}, {2, 16}, {4, 32}, {64, 128}}
					dots |= bits[dy][dx]
				}
			}
			if dots == 0 {
				output.WriteByte(' ')
			} else {
				output.WriteRune('\u2800' + dots)
			}
		}
		output.WriteString("\x1b[0m")
		if y+4 < len(bitmap) {
			output.WriteByte('\n')
		}
	}
	return output.String()
}

func renderRasterQRCode(img image.Image, maxWidth int) (string, error) {
	bounds := img.Bounds()
	if bounds.Dx() < 1 || bounds.Dy() < 1 {
		return "", fmt.Errorf("二维码尺寸无效")
	}
	targetWidth := min(bounds.Dx(), maxWidth)
	if targetWidth < 21 {
		return "", fmt.Errorf("终端宽度不足")
	}
	targetHeight := max(1, bounds.Dy()*targetWidth/bounds.Dx())

	isDark := func(targetX, targetY int) bool {
		if targetY >= targetHeight {
			return false
		}
		x0 := bounds.Min.X + targetX*bounds.Dx()/targetWidth
		x1 := bounds.Min.X + (targetX+1)*bounds.Dx()/targetWidth
		y0 := bounds.Min.Y + targetY*bounds.Dy()/targetHeight
		y1 := bounds.Min.Y + (targetY+1)*bounds.Dy()/targetHeight
		if x1 <= x0 {
			x1 = x0 + 1
		}
		if y1 <= y0 {
			y1 = y0 + 1
		}
		var luminance uint64
		var count uint64
		for y := y0; y < y1 && y < bounds.Max.Y; y++ {
			for x := x0; x < x1 && x < bounds.Max.X; x++ {
				r, g, b, a := img.At(x, y).RGBA()
				// Composite transparency over white before thresholding.
				r += 0xffff - a
				g += 0xffff - a
				b += 0xffff - a
				luminance += (299*uint64(r) + 587*uint64(g) + 114*uint64(b)) / 1000
				count++
			}
		}
		return count > 0 && luminance/count < 0x8000
	}

	return renderQRCells(targetWidth, targetHeight, isDark), nil
}

func renderQRCells(width, height int, isDark func(x, y int) bool) string {
	var output strings.Builder
	for y := 0; y < height; y += 2 {
		for x := 0; x < width; x++ {
			top, bottom := isDark(x, y), isDark(x, y+1)
			switch {
			case top && bottom:
				output.WriteString("\x1b[40m ")
			case top:
				output.WriteString("\x1b[30;47m▀")
			case bottom:
				output.WriteString("\x1b[30;47m▄")
			default:
				output.WriteString("\x1b[47m ")
			}
		}
		output.WriteString("\x1b[0m")
		if y+2 < height {
			output.WriteByte('\n')
		}
	}
	return output.String()
}

func centerBlock(block string, width int) string {
	lines := strings.Split(block, "\n")
	for index, line := range lines {
		padding := max(0, (width-lipgloss.Width(line))/2)
		lines[index] = strings.Repeat(" ", padding) + line
	}
	return strings.Join(lines, "\n")
}
