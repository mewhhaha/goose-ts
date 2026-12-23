// Package io holds the one interface that output code needs. The program only writes strings.
package io

type Writer interface {
	WriteString(s string) (n int, err error)
}
