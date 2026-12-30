package tui

import (
	"io"
	"os"
	"sync"
)

// Bubble Tea coalesces View calls before writing a frame. Queue placements
// until the actual terminal write so a discarded frame cannot lose an image.
type kittyPlacements struct {
	mu      sync.Mutex
	sent    map[uint32]bool
	pending []nativeImagePreview
}

func newKittyPlacements() *kittyPlacements {
	return &kittyPlacements{sent: make(map[uint32]bool)}
}

func (k *kittyPlacements) queue(p nativeImagePreview) {
	k.mu.Lock()
	defer k.mu.Unlock()
	if k.sent[p.id] {
		return
	}
	k.sent[p.id] = true
	k.pending = append(k.pending, p)
}

func (k *kittyPlacements) flush(w io.Writer) error {
	k.mu.Lock()
	defer k.mu.Unlock()
	for _, p := range k.pending {
		if _, err := io.WriteString(w, p.transmit); err != nil {
			return err
		}
	}
	k.pending = nil
	return nil
}

type terminalOutput struct {
	*os.File
	kitty *kittyPlacements
}

func (o terminalOutput) Write(data []byte) (int, error) {
	if err := o.kitty.flush(o.File); err != nil {
		return 0, err
	}
	return o.File.Write(data)
}

// TerminalOutput preserves the terminal file descriptor for window sizing.
func (m Model) TerminalOutput(file *os.File) io.Writer {
	if m.imageConfig.protocol != imageProtocolKitty {
		return file
	}
	return terminalOutput{file, m.kitty}
}
