package main

import (
	"bytes"
	"flag"
	"strings"
	"testing"
)

func TestTokenHelpAndPrecedence(t *testing.T) {
	const secret = "secret-from-env"
	t.Setenv("MIXSOCIAL_XHS_TOKEN", secret)
	for _, arg := range []string{"-h", "--help"} {
		flags := flag.NewFlagSet("mixsocial", flag.ContinueOnError)
		var output bytes.Buffer
		flags.SetOutput(&output)
		registerToken(flags)
		if err := flags.Parse([]string{arg}); err != flag.ErrHelp {
			t.Fatal(err)
		}
		if !strings.Contains(output.String(), "-xhs-token") || strings.Contains(output.String(), secret) {
			t.Fatalf("invalid usage: %s", output.String())
		}
	}
	for _, test := range []struct {
		args []string
		want string
	}{
		{nil, secret},
		{[]string{"--xhs-token=override"}, "override"},
		{[]string{"--xhs-token="}, ""},
	} {
		flags := flag.NewFlagSet("mixsocial", flag.ContinueOnError)
		token := registerToken(flags)
		if err := flags.Parse(test.args); err != nil {
			t.Fatal(err)
		}
		if token() != test.want {
			t.Fatal("wrong token precedence")
		}
	}
}
