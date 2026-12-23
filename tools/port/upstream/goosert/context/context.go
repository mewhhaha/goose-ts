// Package context is the standard package for a program that never cancels work.
package context

type Context interface {
	Err() error
	Value(key any) any
}

type background struct{}

func (background) Err() error        { return nil }
func (background) Value(key any) any { return nil }

func Background() Context { return background{} }
