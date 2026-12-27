package main

// Complete-or-nothing files named by the user. Directories that Raven owns are published by
// support/publish.odin (another contract, docs/migration/raven-native.md 14.4).

Output_File :: struct {
	path: string,
	data: string,
}
