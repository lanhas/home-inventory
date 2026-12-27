package main

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
)

func install(target, archive, expected, signature string, launch func(string) error) error {
	if !filepath.IsAbs(target) || filepath.Clean(target) != target || filepath.Dir(target) == target || !filepath.IsAbs(archive) {
		return errLayout
	}
	current, err := inspect(target)
	if err != nil {
		return err
	}
	// Stage on the same volume. Neither the roaming inventory nor the household
	// service directory is part of this transaction.
	work, err := os.MkdirTemp(filepath.Dir(target), ".jiayou-install-")
	if err != nil {
		return errors.New("无法写入应用所在目录，请将家有移至个人可写的独立目录")
	}
	next := filepath.Join(work, "next")
	previous := filepath.Join(work, "previous")
	if err := os.Mkdir(next, 0700); err != nil {
		os.Remove(work)
		return err
	}
	// Never recursively remove work: previous may be the only good copy if a
	// lock prevents rollback. Cleanup is limited to our extracted tree.
	defer os.Remove(work)
	defer os.RemoveAll(next)
	if err := unpack(archive, expected, signature, next); err != nil {
		return err
	}
	incoming, err := inspect(next)
	if err != nil {
		return err
	}
	if slices.Compare(incoming[:3], current[:3]) <= 0 || incoming[3] <= current[3] {
		return errors.New("版本号和构建号都必须高于当前版本")
	}
	if err := os.Rename(target, previous); err != nil {
		return errors.New("无法替换应用目录，请检查写入权限并关闭其他家有窗口后再试")
	}
	restore := func() error {
		if err := os.Rename(previous, target); err != nil {
			return fmt.Errorf("无法恢复原安装目录，原版保留在 %s", previous)
		}
		if err := launch(target); err != nil {
			return errors.New("已恢复原版，请手动重新打开家有")
		}
		return errors.New("未能安装或启动新版，已重新打开原版")
	}
	if err := os.Rename(next, target); err != nil {
		return restore()
	}
	if err := launch(target); err != nil {
		if err := os.Rename(target, next); err != nil {
			return fmt.Errorf("新版启动失败，原版保留在 %s", previous)
		}
		return restore()
	}
	// Leave the old folder alone if another process added or modified files.
	if old, err := inspect(previous); err == nil && slices.Equal(old, current) {
		os.RemoveAll(previous)
	}
	return nil
}
