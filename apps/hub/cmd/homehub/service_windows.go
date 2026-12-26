package main

import (
	"context"
	"golang.org/x/sys/windows/svc"
	"net"
)

const serviceName = "HomeInventoryHub"

type windowsService struct{ opts options }

func runService(o options) error {
	isService, err := svc.IsWindowsService()
	if err != nil {
		return err
	}
	if !isService {
		return console(o)
	}
	return svc.Run(serviceName, windowsService{o})
}
func (s windowsService) Execute(_ []string, requests <-chan svc.ChangeRequest, status chan<- svc.Status) (bool, uint32) {
	status <- svc.Status{State: svc.StartPending, WaitHint: 15000}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	running := make(chan struct{})
	finished := make(chan error, 1)
	go func() { finished <- serve(ctx, s.opts, func(net.Addr) { close(running) }) }()
	current := svc.Status{State: svc.StartPending}
	for {
		select {
		case <-running:
			running = nil
			current = svc.Status{State: svc.Running, Accepts: svc.AcceptStop | svc.AcceptShutdown}
			status <- current
		case err := <-finished:
			if err != nil {
				return true, 1
			}
			return false, 0
		case req, ok := <-requests:
			if !ok {
				cancel()
				<-finished
				return false, 0
			}
			switch req.Cmd {
			case svc.Interrogate:
				status <- current
			case svc.Stop, svc.Shutdown:
				status <- svc.Status{State: svc.StopPending, WaitHint: 15000}
				cancel()
				if err := <-finished; err != nil {
					return true, 2
				}
				return false, 0
			}
		}
	}
}
