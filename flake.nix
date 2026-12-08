{
  description = "Subscription quota monitor plugin for DankMaterialShell";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { nixpkgs, ... }:
    let
      inherit (nixpkgs) lib;
      manifest = lib.importJSON ./plugin.json;
      pluginFiles = [
        "agy_usage.py"
        "plugin.json"
        "QuotaI18n.qml"
        "QuotaIndicator.qml"
        "QuotaLogic.qml"
        "QuotaMonitorSettings.qml"
        "QuotaMonitorWidget.qml"
        "QuotaServiceLogo.qml"
        "QuotaTranslations.js"
        "logos/LICENSE"
        "logos/antigravity.svg"
        "logos/claude.svg"
        "logos/codex.svg"
        "translations/zh.json"
        "translations/zh_CN.json"
      ];
      src = lib.fileset.toSource {
        root = ./.;
        fileset = lib.fileset.unions (
          map (file: ./. + "/${file}") pluginFiles
          ++ [
            ./quota.py
            ./mcp_server.py
            ./test_agy_usage.py
            ./test_quota.py
            ./test_mcp_server.py
          ]
        );
      };
    in
    {
      packages = lib.genAttrs [ "x86_64-linux" "aarch64-linux" ] (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          python = "${pkgs.python3}/bin/python3";
          dms-quota = pkgs.stdenvNoCC.mkDerivation {
            pname = "dms-quota";
            inherit (manifest) version;
            inherit src;

            dontBuild = true;
            doCheck = true;
            checkPhase = ''
              runHook preCheck
              ${python} -B -m unittest -v test_quota test_agy_usage test_mcp_server
              runHook postCheck
            '';

            installPhase = ''
              runHook preInstall

              # Home Manager links this output directly into the DMS plugins directory.
              for file in ${lib.escapeShellArgs pluginFiles}; do
                install -Dm644 "$file" "$out/$file"
              done

              for file in QuotaMonitorSettings.qml QuotaMonitorWidget.qml; do
                substituteInPlace "$out/$file" \
                  --replace-fail '["python3", root.scriptPath' \
                  '["${python}", root.scriptPath'
              done

              {
                printf '#!%s\n' '${python}'
                cat quota.py
              } > "$out/quota.py"
              chmod +x "$out/quota.py"
              {
                printf '#!%s\n' '${python}'
                cat mcp_server.py
              } > "$out/mcp_server.py"
              chmod +x "$out/mcp_server.py"
              mkdir -p "$out/bin"
              ln -s ../quota.py "$out/bin/dms-quota"
              ln -s ../mcp_server.py "$out/bin/dms-quota-mcp"

              runHook postInstall
            '';

            meta = {
              inherit (manifest) description;
              mainProgram = "dms-quota";
              platforms = [
                "x86_64-linux"
                "aarch64-linux"
              ];
            };
          };
        in
        {
          inherit dms-quota;
          default = dms-quota;
        }
      );
    };
}
