# Public fixture for isolated test VMs only.
let
  user = "viewer";
  password = "fixture";
in
{
  inherit user password;
  login = "-u ${user}:${password}";
}
