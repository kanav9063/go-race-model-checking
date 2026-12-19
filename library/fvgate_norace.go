// +build !race

package fvgate

import (
	"sync"
	"unsafe"
)

func At(name string)                                               {}
func GuardedBy(l sync.Locker, p unsafe.Pointer, n uintptr)         {}
func WritesGuardedBy(l sync.Locker, p unsafe.Pointer, n uintptr)   {}
func Release(l sync.Locker)                                        {}
func MapPtr(m interface{}) unsafe.Pointer                          { return nil }
