package main

import (
	"bufio"
	"context"
	"encoding/json"
	"os"
	"regexp"
	"strings"

	"github.com/1password/onepassword-sdk-go"
)

type request struct {
	Operation string `json:"operation"`
	Account   string `json:"account"`
	Vault     string `json:"vault"`
	Item      string `json:"item"`
}

type response struct {
	Data  any    `json:"data,omitempty"`
	Error string `json:"error,omitempty"`
}

type login struct {
	ID       string    `json:"id"`
	Title    string    `json:"title"`
	Vault    vault     `json:"vault"`
	Category string    `json:"category"`
	URLs     []website `json:"urls"`
}

type vault struct {
	ID   string `json:"id"`
	Name string `json:"name"`
}

type website struct {
	Href string `json:"href"`
}

type credentials struct {
	Username string `json:"username"`
	Password string `json:"password"`
}

var identifier = regexp.MustCompile(`^[a-zA-Z0-9]{1,64}$`)

func main() {
	input := bufio.NewScanner(os.Stdin)
	input.Buffer(make([]byte, 1024), 4096)
	output := json.NewEncoder(os.Stdout)
	var client *onepassword.Client
	var account string
	for input.Scan() {
		var req request
		result := response{Error: "invalidRequest"}
		if json.Unmarshal(input.Bytes(), &req) == nil && valid(req) && (account == "" || account == req.Account) {
			result = response{Error: "authorization"}
			if client == nil {
				account = req.Account
				client, _ = onepassword.NewClient(context.Background(),
					onepassword.WithDesktopAppIntegration(account),
					onepassword.WithIntegrationInfo("SnelWachtwoord", "v0.1.6"))
			}
			if client != nil {
				if req.Operation == "list" {
					result = listLogins(client)
				} else {
					result = getCredentials(client, req)
				}
			}
		}
		if output.Encode(result) != nil {
			return
		}
	}
}

func valid(req request) bool {
	if strings.TrimSpace(req.Account) != req.Account || len(req.Account) == 0 || len(req.Account) > 512 {
		return false
	}
	return req.Operation == "list" && req.Vault == "" && req.Item == "" ||
		req.Operation == "get" && identifier.MatchString(req.Vault) && identifier.MatchString(req.Item)
}

func listLogins(client *onepassword.Client) response {
	ctx := context.Background()
	vaults, err := client.Vaults().List(ctx)
	if err != nil {
		return response{Error: "requestFailed"}
	}
	logins := make([]login, 0)
	for _, source := range vaults {
		items, err := client.Items().List(ctx, source.ID, onepassword.NewItemListFilterTypeVariantByState(
			&onepassword.ItemListFilterByStateInner{Active: true}))
		if err != nil {
			return response{Error: "requestFailed"}
		}
		for _, item := range items {
			if item.Category != onepassword.ItemCategoryLogin || item.State != onepassword.ItemStateActive {
				continue
			}
			entry := login{ID: item.ID, Title: item.Title, Category: "LOGIN", Vault: vault{ID: source.ID, Name: source.Title}}
			for _, site := range item.Websites {
				entry.URLs = append(entry.URLs, website{Href: site.URL})
			}
			logins = append(logins, entry)
		}
	}
	return response{Data: logins}
}

func getCredentials(client *onepassword.Client, req request) response {
	base := "op://" + req.Vault + "/" + req.Item + "/"
	usernameRef, passwordRef := base+"username", base+"password"
	resolved, err := client.Secrets().ResolveAll(context.Background(), []string{usernameRef, passwordRef})
	if err != nil {
		return response{Error: "requestFailed"}
	}
	password := resolved.IndividualResponses[passwordRef]
	if password.Error != nil && password.Error.Type == onepassword.ResolveReferenceErrorTypeVariantFieldNotFound {
		return response{Error: "missingPassword"}
	}
	if !sameItem(password.Content, req) {
		return response{Error: "requestFailed"}
	}
	if password.Content.Secret == "" {
		return response{Error: "missingPassword"}
	}
	result := credentials{Password: password.Content.Secret}
	username := resolved.IndividualResponses[usernameRef]
	if sameItem(username.Content, req) {
		result.Username = username.Content.Secret
	} else if username.Error == nil || username.Error.Type != onepassword.ResolveReferenceErrorTypeVariantFieldNotFound {
		return response{Error: "requestFailed"}
	}
	return response{Data: result}
}

func sameItem(value *onepassword.ResolvedReference, req request) bool {
	return value != nil && value.VaultID == req.Vault && value.ItemID == req.Item
}
