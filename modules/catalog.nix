# Static identity of every application, assembled from one file per service in
# ./catalog. Adding an application means adding a file; no central list changes.
#
# Files hold plain data that documentation can read without evaluating a host,
# plus an optional `facts` function for values that follow configuration.
let
  directory = ./catalog;
  files = builtins.filter (file: builtins.match ".+\\.nix" file != null) (
    builtins.attrNames (builtins.readDir directory)
  );
  entries = builtins.listToAttrs (
    map (file: {
      name = builtins.head (builtins.match "(.+)\\.nix" file);
      value = import (directory + "/${file}");
    }) files
  );
  ofClass =
    class:
    removeAttrs entries (
      builtins.filter (name: entries.${name}.class != class) (builtins.attrNames entries)
    );
in
{
  core = ofClass "core";
  optional = ofClass "optional";
  all = entries;
}
