# Runs with: tofu test (no Hetzner or Tailscale account needed).
mock_provider "tailscale" {}
mock_provider "hcloud" {
  # The server takes the firewall ID as a number, and the default mock is a word.
  mock_resource "hcloud_firewall" {
    defaults = { id = "7" }
  }
}

variables {
  name                = "prod-1"
  server_type         = "cpx22"
  location            = "hel1"
  ssh_key_ids         = ["1"]
  operator_public_key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5 operator: laptop #1"
  server_tags         = ["tag:server", "tag:server-prod-1"]
  cloudflare_ips      = { ipv4 = ["192.0.2.0/24"], ipv6 = ["2001:db8::/32"] }
}

run "first_boot" {
  command = apply

  assert {
    condition     = hcloud_server.this.delete_protection && hcloud_server.this.rebuild_protection
    error_message = "A new server is not protected by default."
  }
  assert {
    condition     = yamldecode(hcloud_server.this.user_data).users[0].ssh_authorized_keys == [var.operator_public_key]
    error_message = "The operator key does not survive the YAML."
  }
  assert {
    condition     = [for f in yamldecode(hcloud_server.this.user_data).write_files : jsondecode(f.content) if f.path == "/etc/docker/daemon.json"][0] == { log-driver = "json-file", log-opts = { max-size = "10m", max-file = "3" } }
    error_message = "Docker does not write the size-limited json-file logs that the collector reads."
  }
  assert {
    condition     = length(tailscale_tailnet_key.this.key) > 0 && anytrue([for c in yamldecode(hcloud_server.this.user_data).runcmd : strcontains(c, "tailscale up --ssh --auth-key=${tailscale_tailnet_key.this.key} ")])
    error_message = "cloud-init does not hold the tailnet key of this server, so the server never joins the tailnet."
  }
}

run "a_rotated_operator_key_leaves_the_server_alone" {
  command = plan
  variables {
    ssh_key_ids = ["2"]
  }

  assert {
    condition     = hcloud_server.this.ssh_keys == tolist(["1"])
    error_message = "A new operator key changes the server, and the provider would replace it."
  }
}

run "a_replaced_server_gets_the_new_operator_key" {
  command = plan
  variables {
    ssh_key_ids = ["2"]
  }
  plan_options {
    replace = [hcloud_server.this]
  }

  assert {
    condition     = hcloud_server.this.ssh_keys == tolist(["2"])
    error_message = "A replaced server would get the old operator key."
  }
}

run "rejects_another_image" {
  command = plan
  variables {
    image = "ubuntu-26.04"
  }
  expect_failures = [var.image]
}

run "rejects_a_second_line_in_the_operator_key" {
  command = plan
  variables {
    operator_public_key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5 operator\nruncmd: [reboot]"
  }
  expect_failures = [var.operator_public_key]
}

run "rejects_an_unknown_key_type" {
  command = plan
  variables {
    operator_public_key = "ssh-dss AAAAB3NzaC1kc3M operator"
  }
  expect_failures = [var.operator_public_key]
}
