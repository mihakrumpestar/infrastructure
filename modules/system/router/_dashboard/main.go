package main

import (
	"log"
	"os"
)

const snapshot = "/run/router-dashboard/status.json"

func main() {
	if len(os.Args) == 3 {
		switch os.Args[1] {
		case "collect":
			log.Fatal(collect(os.Args[2]))
		case "serve":
			log.Fatal(serve(os.Args[2]))
		}
	}
	log.Fatal("usage: router-dashboard collect CONFIG | serve LOOPBACK:PORT")
}
