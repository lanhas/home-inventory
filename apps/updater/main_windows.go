//go:build windows

package main

import (
	"errors"
	"flag"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"
	"unsafe"
)

// The Flutter process can already have exited before the helper starts.
func waitForExit(pid uint) error {
	if pid == 0 || pid > 0xffffffff || pid == uint(os.Getpid()) {
		return errors.New("更新进程参数错误")
	}
	handle, err := syscall.OpenProcess(syscall.SYNCHRONIZE, false, uint32(pid))
	if errors.Is(err, syscall.Errno(87)) { // ERROR_INVALID_PARAMETER: no such PID
		return nil
	}
	if err != nil {
		return errors.New("无法确认原版应用已经退出，本次更新已暂停")
	}
	defer syscall.CloseHandle(handle)
	event, err := syscall.WaitForSingleObject(handle, 45000)
	if err != nil || event != syscall.WAIT_OBJECT_0 {
		return errors.New("原版应用仍在运行，请完全退出后重新检查更新")
	}
	return nil
}

func launch(dir string) error {
	cmd := exec.Command(filepath.Join(dir, app))
	cmd.Dir = dir
	if err := cmd.Start(); err != nil {
		return err
	}
	// CreateProcess can succeed before the Windows loader discovers a missing DLL.
	done := make(chan error, 1)
	go func() { done <- cmd.Wait() }()
	select {
	case err := <-done:
		return err
	case <-time.After(5 * time.Second):
		return nil
	}
}

func run() error {
	pid := flag.Uint("pid", 0, "desktop client process ID")
	target := flag.String("target", "", "installed application directory")
	archive := flag.String("archive", "", "downloaded update ZIP")
	digest := flag.String("sha256", "", "SHA-256 from authenticated manifest")
	signature := flag.String("signature", "", "Base64 Ed25519 archive signature")
	flag.Parse()
	if flag.NArg() != 0 || strings.HasPrefix(*target, `\\`) || strings.HasPrefix(*archive, `\\`) {
		return errLayout
	}
	if err := waitForExit(*pid); err != nil {
		return err
	}
	return install(*target, *archive, *digest, *signature, launch)
}

func main() {
	if err := run(); err != nil {
		message, _ := syscall.UTF16PtrFromString(err.Error())
		title, _ := syscall.UTF16PtrFromString("家有 · 更新未完成")
		syscall.NewLazyDLL("user32.dll").NewProc("MessageBoxW").Call(
			0, uintptr(unsafe.Pointer(message)), uintptr(unsafe.Pointer(title)), 0x30)
		os.Exit(1)
	}
}
