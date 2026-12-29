# Reject literal credentials in JSON-like settings before they reach the store.
# Only text can hold a secret: booleans, numbers, null and empty strings pass.
lib:
let
  normalize = key: lib.replaceStrings [ "_" "-" "." " " ] [ "" "" "" "" ] (lib.toLower key);
  fragments = [
    "accesskey"
    "apikey"
    "authheader"
    "authkey"
    "authorization"
    "authpass"
    "botapi"
    "captchakey"
    "cookie"
    "credential"
    "currentpw"
    "encryptionkey"
    "geminikey"
    "newpw"
    "passkey"
    "passphrase"
    "passwd"
    "password"
    "pgpkey"
    "privatekey"
    "rsskey"
    "secret"
    "token"
    "webhookurl"
  ];
  # Jellyfin policies name their password-reset class; it is not a credential.
  exceptions = [ "passwordresetproviderid" ];

  sensitive =
    key:
    let
      name = normalize key;
    in
    !lib.elem name exceptions && lib.any (fragment: lib.hasInfix fragment name) fragments;
  # A key such as `webhook` holds a secret address as text, but Seerr also uses
  # it for a notification agent whose nested settings follow the usual rules.
  sensitiveText =
    key:
    let
      name = normalize key;
    in
    sensitive key || lib.hasSuffix "webhook" name || lib.hasSuffix "webhooks" name;

  noText =
    value:
    if builtins.isString value || builtins.isPath value then
      value == ""
    else if builtins.isList value then
      lib.all noText value
    else if builtins.isAttrs value && !(value ? _secret) then
      lib.all noText (lib.attrValues value)
    else
      true;
  validItem =
    key: value:
    (
      if builtins.isAttrs value then
        !sensitive key || noText value
      else
        !sensitiveText key || noText value
    )
    && valid value;
  # Servarr writes provider fields as `{ name = "apiKey"; value = "..."; }`.
  labelled =
    value:
    lib.filter builtins.isString [
      (value.name or null)
      (value.key or null)
    ];

  # Whether every credential below a value is a well-formed `_secret` reference.
  valid =
    value:
    if builtins.isAttrs value then
      if value ? _secret then
        builtins.attrNames value == [ "_secret" ]
      else
        lib.all (key: validItem key value.${key}) (builtins.attrNames value)
        && (!(value ? value) || lib.all (key: validItem key value.value) (labelled value))
    else if builtins.isList value then
      lib.all valid value
    else
      true;
in
valid
