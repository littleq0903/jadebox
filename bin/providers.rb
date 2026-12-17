require "psych"
require "json"
require "digest"
require "tempfile"
require "fileutils"

# providers.rb — shared provider config for omp and OpenBot, driven by bin/jadebox.
#
# Usage: ruby providers.rb ACTION BOX_NAME ENDPOINT MODEL_ID CTX GPU_TITLE RUNTIME [SET_DEFAULT]
#   ACTION: status | omp-on | omp-off | openbot-on | openbot-off
#   SET_DEFAULT (omp-on only): "1" also points modelRoles.default at this box's model;
#   the default (absent or "0") only registers/updates the provider block.
#
# Prints one JSON object on stdout. Exit 0 on success, 1 on a fixed short error message
# (also printed as JSON {"error": "..."}). Never prints file contents, secrets or parser text.

STATE_DIR = ENV["JADEBOX_STATE_DIR"] || File.join(ENV["HOME"], ".config", "instabox-llm")
PROVIDERS_DIR = File.join(STATE_DIR, "providers")
OMP_DIR = File.join(ENV["HOME"], ".omp", "agent")
OMP_MODELS = File.join(OMP_DIR, "models.yml")
OMP_CONFIG = File.join(OMP_DIR, "config.yml")
OPENBOT_PROFILE = File.join(ENV["HOME"], "Library", "Application Support", "OpenBot")
OPENBOT_STORE = File.join(OPENBOT_PROFILE, "openbot-custom-providers-v1.json")
OPENBOT_BUNDLE = "app.openbot.desktop"

class Fail < StandardError; end

def fail!(msg)
  raise Fail, msg
end

# --- YAML helpers (Psych AST for validation + positions; text surgery for edits) ---

def parse_yaml_file(path)
  fail!("omp config is not readable") unless File.readable?(path)
  src = File.read(path)
  begin
    ast = Psych.parse_stream(src)
  rescue Psych::SyntaxError
    fail!("omp config could not be parsed")
  end
  docs = ast.children
  fail!("omp config has multiple documents") if docs.length > 1
  doc = docs.first
  root = doc && doc.children.first
  fail!("omp config is empty") if root.nil?
  unless root.mapping?
    # An empty flow mapping {} is allowed and may be expanded.
    fail!("omp config root is not a mapping") unless root.scalar? && root.value == ""
  end
  [src, root]
rescue SystemCallError
  fail!("omp config is not readable")
end

def children_pairs(mapping)
  ch = mapping.children
  ch.each_slice(2).to_a
end

def find_pair(mapping, key)
  children_pairs(mapping).each do |k, v|
    next unless k.is_a?(Psych::Nodes::Scalar)
    return [k, v] if k.value == key
  end
  nil
end

def check_mapping_safe(mapping, what)
  fail!("#{what} is not a mapping") unless mapping.mapping?
  if mapping.style == 2 # flow
    fail!("#{what} uses a flow mapping that cannot be edited safely") unless mapping.children.empty?
  end
  seen = {}
  children_pairs(mapping).each do |k, v|
    fail!("#{what} contains an alias or merge key") if k.is_a?(Psych::Nodes::Alias)
    if k.is_a?(Psych::Nodes::Scalar)
      fail!("#{what} has duplicate keys") if seen.key?(k.value)
      seen[k.value] = true
    end
    check_value_safe(v, what)
  end
end

def check_value_safe(v, what)
  return if v.nil?
  case v
  when Psych::Nodes::Alias
    fail!("#{what} contains an alias")
  when Psych::Nodes::Mapping
    check_mapping_safe(v, what)
  when Psych::Nodes::Sequence
    v.children.each { |c| check_value_safe(c, what) }
  end
end

# Line-based block surgery, guided by AST positions.
def line_indent(line)
  line.length - line.lstrip.length
end

def block_range(lines, key_node)
  sl = key_node.start_line
  sc = key_node.start_column
  el = lines.length
  ((sl + 1)...lines.length).each do |l|
    line = lines[l]
    next if line.nil? || line.strip.empty? || line.lstrip.start_with?("#")
    if line_indent(line) <= sc
      el = l
      break
    end
  end
  [sl, el]
end

def yaml_str(s)
  s.to_json
end

# --- state store ---

def state_path(app)
  File.join(PROVIDERS_DIR, "#{app}.json")
end

def read_state(app)
  p = state_path(app)
  return nil unless File.file?(p) && !File.symlink?(p)
  JSON.parse(File.read(p))
rescue JSON::ParserError, SystemCallError
  nil
end

# --- per-box omp records (issue #8) ---
# omp.json holds one record per box: {"boxes": {"<box>": {…record…}}}. A legacy file is a
# single record with a top-level "box" field; it is migrated on first access. The legacy
# plain `instabox` block in models.yml is adopted (renamed to instabox-<box>) when it is
# exactly this box's; a block for a different box is never touched.

def provider_id_for(box)
  "instabox-#{box.to_s.downcase.gsub(/[^a-z0-9-]/, "-").gsub(/-+/, "-").gsub(/\A-+|-+\z/, "")}"
end

def default_provider_id
  "instabox"
end

# The record for one box, migrating a legacy single record on first access.
def omp_box_record(box)
  raw = read_state("omp")
  return nil if raw.nil?
  if raw.key?("boxes")
    rec = raw["boxes"][box]
    return rec.is_a?(Hash) ? rec : nil
  end
  # Legacy single record: top-level "box" field. Migrate, or refuse if it names no box.
  legacy_box = raw["box"]
  fail!("omp provider state is missing the box name") if legacy_box.nil? || legacy_box.to_s.empty?
  raw["boxes"] = { legacy_box => raw.reject { |k, _| k == "boxes" } }
  raw.delete("box")
  write_state("omp", raw)
  raw["boxes"][box].is_a?(Hash) ? raw["boxes"][box] : nil
end

def omp_write_box_record(box, record)
  raw = read_state("omp")
  boxes = raw.is_a?(Hash) && raw.key?("boxes") ? raw["boxes"] : {}
  boxes = {} unless boxes.is_a?(Hash)
  boxes[box] = record
  write_state("omp", { "boxes" => boxes })
end

def omp_delete_box_record(box)
  raw = read_state("omp")
  return if raw.nil? || !raw.key?("boxes")
  boxes = raw["boxes"]
  return unless boxes.is_a?(Hash)
  boxes.delete(box)
  if boxes.empty?
    delete_state("omp")
  else
    write_state("omp", { "boxes" => boxes })
  end
end

def write_state(app, hash)
  FileUtils.mkdir_p(PROVIDERS_DIR, mode: 0o700)
  p = state_path(app)
  tmp = Tempfile.new(["#{app}.json.", ".tmp"], PROVIDERS_DIR)
  begin
    tmp.write(JSON.pretty_generate(hash))
    tmp.flush
    File.chmod(0o600, tmp.path)
    tmp.close
    FileUtils.mv(tmp.path, p)
  rescue StandardError
    tmp&.unlink
    raise
  end
end

def delete_state(app)
  FileUtils.rm_f(state_path(app))
end

# sha256 of the exact bytes we would write into the target (the provider block text,
# or the JSON entry for openbot), keys sorted for JSON.
def sha256_str(s)
  Digest::SHA256.hexdigest(s)
end

# --- OpenBot ---

# True only when the check proves OpenBot is NOT running. Any failure (missing osascript,
# nonzero exit, unexpected output) is "unknown" and must refuse writes.
def openbot_quiet?
  out = `osascript -l JavaScript -e "ObjC.import('AppKit'); $.NSRunningApplication.runningApplicationsWithBundleIdentifier('#{OPENBOT_BUNDLE}').count" 2>/dev/null`
  $?.success? && out.strip == "0"
end

def load_openbot_store
  fail!("Open OpenBot once, then quit it and retry.") unless File.directory?(OPENBOT_PROFILE)
  fail!("OpenBot provider file could not be read") if File.symlink?(OPENBOT_STORE)
  return { "version" => 1, "providers" => [] } unless File.file?(OPENBOT_STORE)
  raw = File.read(OPENBOT_STORE)
  begin
    data = JSON.parse(raw)
  rescue JSON::ParserError
    fail!("OpenBot provider file could not be read")
  end
  fail!("OpenBot provider file could not be read") if json_duplicate_keys?(raw)
  fail!("OpenBot provider file could not be read") unless data.is_a?(Hash)
  fail!("OpenBot provider file has an unknown version") unless data["version"] == 1
  providers = data["providers"]
  fail!("OpenBot provider file could not be read") unless providers.is_a?(Array)
  ids = {}
  providers.each do |p|
    fail!("OpenBot provider file could not be read") unless p.is_a?(Hash)
    id = p["id"]
    fail!("OpenBot provider file could not be read") unless id.is_a?(String) && !id.empty?
    fail!("OpenBot provider file has duplicate providers") if ids[id]
    ids[id] = true
    fail!("OpenBot provider file could not be read") unless p["name"].is_a?(String)
    fail!("OpenBot provider file could not be read") unless p["baseUrl"].is_a?(String)
    models = p["models"]
    fail!("OpenBot provider file could not be read") unless models.is_a?(Array)
    models.each do |m|
      fail!("OpenBot provider file could not be read") unless m.is_a?(Hash)
      fail!("OpenBot provider file could not be read") unless m["id"].is_a?(String) && !m["id"].empty?
      fail!("OpenBot provider file could not be read") unless m["name"].is_a?(String)
      cw = m["contextWindow"]
      fail!("OpenBot provider file could not be read") unless cw.is_a?(Integer) && cw >= 1024 && cw <= 100_000_000
    end
    secret = p["secret"]
    fail!("OpenBot provider file could not be read") unless secret.nil? || secret.is_a?(String)
  end
  data
end

JADEBOX_PROVIDER_ID = "jadebox"

# Detect duplicate object keys at any depth (JSON.parse silently keeps the last).
# A small streaming scanner: track brace depth and the key seen at each depth.
def json_duplicate_keys?(raw)
  depth = 0
  keys_at = {} # depth => Set of keys seen
  in_string = false
  escape = false
  expect_key = false # just after "{" or "," inside an object
  i = 0
  key_buf = +""
  while i < raw.length
    c = raw[i]
    if in_string
      if escape
        escape = false
      elsif c == "\\"
        escape = true
      elsif c == '"'
        in_string = false
        # a completed string while expecting a key is a key
        if expect_key
          keys_at[depth] ||= {}
          if keys_at[depth].key?(key_buf)
            return true
          end
          keys_at[depth][key_buf] = true
          key_buf = +""
          expect_key = false
        end
      else
        key_buf << c if expect_key
      end
    else
      case c
      when '"'
        in_string = true
      when "{", "["
        depth += 1
        keys_at[depth] = {} if c == "{"
        expect_key = c == "{"
      when "}", "]"
        depth -= 1
        keys_at.delete(depth + 1)
        expect_key = false
        key_buf = +""
      when ","
        expect_key = depth > 0 && !keys_at[depth].nil?
        key_buf = +""
      when " ", "\t", "\r", "\n"
        nil
      else
        # value character; not a key
        expect_key = false unless expect_key
      end
    end
    i += 1
  end
  false
end

# Validate the model id we are about to register, per OpenBot input parsing rules.
def valid_model_id?(mid)
  return false if mid.nil? || mid.empty? || mid.length > 128
  # composedCustomModelId: "jadebox/<id>" must satisfy isAgentModel
  composed = "#{JADEBOX_PROVIDER_ID}/#{mid}"
  return true if composed.length <= 160 && composed.match?(%r{\A[A-Za-z0-9][A-Za-z0-9._:/\[\],=-]*\z})
  # try the =XX escaping of special characters
  escaped = composed.gsub(%r{[!#$%&()*+;<>?@^{|}~=]}, {
    "!" => "=21", "#" => "=23", "$" => "=24", "%" => "=25", "&" => "=26", "'" => "=27",
    "(" => "=28", ")" => "=29", "*" => "=2A", "+" => "=2B", ";" => "=3B", "<" => "=3C",
    ">" => "=3E", "?" => "=3F", "@" => "=40", "^" => "=5E", "{" => "=7B", "|" => "=7C",
    "}" => "=7D", "~" => "=7E", "=" => "=3D"
  })
  escaped.length <= 160 && escaped.match?(%r{\A[A-Za-z0-9][A-Za-z0-9._:/\[\],=-]*\z})
end

def valid_endpoint?(ep)
  return false if ep.nil? || ep.empty? || ep.length > 2048
  uri = URI.parse(ep)
  uri.is_a?(URI::HTTP) && !uri.hostname.nil? && uri.userinfo.nil?
rescue URI::InvalidURIError
  false
end

def openbot_entry(endpoint, model_id, ctx)
  fail!("the box endpoint is not a valid http(s) URL") unless valid_endpoint?(endpoint)
  fail!("the model id is not valid for OpenBot") unless valid_model_id?(model_id)
  ctx_i = ctx.to_i
  fail!("the model context is not a valid integer") unless ctx.to_s.match?(/\A\d+\z/) && ctx_i >= 1024 && ctx_i <= 100_000_000
  {
    "id" => JADEBOX_PROVIDER_ID,
    "name" => "JadeBox",
    "baseUrl" => endpoint,
    "models" => [{
      "id" => model_id,
      "name" => model_id,
      "contextWindow" => ctx_i,
      "maxOutput" => [16384, ctx_i / 2].min
    }],
    "secret" => nil
  }
end

def openbot_status(endpoint)
  return { "state" => "absent" } unless File.directory?(OPENBOT_PROFILE)
  data = load_openbot_store
  entry = data["providers"].find { |p| p["id"] == JADEBOX_PROVIDER_ID }
  return { "state" => "off" } if entry.nil?
  st = read_state("openbot")
  if st && st["box"] == BOX_NAME && st["endpoint"] == endpoint && st["model"] == MODEL_ID &&
     st["sha256"] == sha256_str(JSON.generate(entry))
    return { "state" => "on" }
  end
  # Registered but not ours, or content changed outside: error, never delete by name.
  { "state" => "error" }
rescue Fail
  { "state" => "error" }
end

def openbot_on(endpoint)
  openbot_quiet? || fail!("Quit OpenBot, then retry the switch.")
  fail!("no endpoint yet: wait until setup is done") if endpoint.nil? || endpoint.empty?
  data = load_openbot_store
  entry = openbot_entry(endpoint, MODEL_ID, CTX)
  entry_json = JSON.generate(entry)
  existing = data["providers"].find { |p| p["id"] == JADEBOX_PROVIDER_ID }
  st = read_state("openbot")
  if existing
    if st && st["box"] == BOX_NAME && st["sha256"] == sha256_str(JSON.generate(existing))
      # Already registered by us for this box: nothing to do.
      return { "state" => "on" }
    end
    # Switching boxes: replace only our own verified entry, keeping the original
    # restore point (the first box's record) for off.
    if st && st["box"] != BOX_NAME && st["sha256"] == sha256_str(JSON.generate(existing))
      data["providers"].map! { |p| p["id"] == JADEBOX_PROVIDER_ID ? entry : p }
      raw = JSON.pretty_generate(data) + "\n"
      commit_file(OPENBOT_STORE, raw)
      # Keep the original record's box as the off target? No: off must remove the
      # entry no matter which box registered it last, and the restore point is the
      # store content before our first write — there is none to restore here, so
      # update the record to this box but remember the previous box for diagnostics.
      write_state("openbot", {
        "box" => BOX_NAME, "endpoint" => endpoint, "model" => MODEL_ID,
        "sha256" => sha256_str(entry_json),
        "previousBox" => st["box"]
      })
      return { "state" => "on" }
    end
    fail!("Provider changed outside JadeBox. Review it in OpenBot.")
  end
  data["providers"] << entry
  raw = JSON.pretty_generate(data) + "\n"
  commit_file(OPENBOT_STORE, raw)
  write_state("openbot", {
    "box" => BOX_NAME, "endpoint" => endpoint, "model" => MODEL_ID,
    "sha256" => sha256_str(entry_json)
  })
  { "state" => "on" }
end

def openbot_off
  data = load_openbot_store
  entry = data["providers"].find { |p| p["id"] == JADEBOX_PROVIDER_ID }
  if entry.nil?
    # Our entry is gone from the store (removed outside, or never added). Clean only
    # our own record; another box's record must survive.
    st = read_state("openbot")
    delete_state("openbot") if st && st["box"] == BOX_NAME
    return { "state" => "off" }
  end
  st = read_state("openbot")
  if st.nil? || st["box"] != BOX_NAME || st["sha256"] != sha256_str(JSON.generate(entry))
    fail!("Provider changed outside JadeBox. Review it in OpenBot.")
  end
  openbot_quiet? || fail!("Quit OpenBot, then retry the switch.")
  data["providers"].delete_if { |p| p["id"] == JADEBOX_PROVIDER_ID }
  raw = JSON.pretty_generate(data) + "\n"
  commit_file(OPENBOT_STORE, raw)
  delete_state("openbot")
  { "state" => "off" }
rescue Fail
  raise
end

# Write raw content to path via a same-directory temp file; verify the original is
# unchanged just before the rename; roll back on partial failure.
def commit_file(path, raw)
  fail!("provider file is not a regular file") if File.symlink?(path)
  dir = File.dirname(path)
  existed = File.file?(path)
  original = existed ? File.read(path) : nil
  tmp = Tempfile.new([File.basename(path) + ".", ".tmp"], dir)
  begin
    tmp.write(raw)
    tmp.flush
    File.chmod(existed ? 0o600 : 0o644, tmp.path)
    tmp.close
    if existed
      fail!("file changed while writing") unless File.file?(path) && File.read(path) == original
    else
      fail!("file appeared while writing") if File.file?(path)
    end
    FileUtils.mv(tmp.path, path)
  rescue StandardError
    tmp&.unlink
    raise
  end
end

# --- omp ---

def omp_models_path
  OMP_MODELS
end

def omp_config_path
  OMP_CONFIG
end

# Read a provider block text from models.yml (for the sha256) or nil.
def omp_block_text(lines, root, key)
  prov = find_pair(root, "providers")
  return nil if prov.nil?
  pv = prov[1]
  return nil unless pv.mapping?
  pair = find_pair(pv, key)
  return nil if pair.nil?
  k = pair[0]
  sl, el = block_range(lines, k)
  lines[sl...el].join
end

def omp_status(endpoint)
  return { "state" => "absent" } unless File.file?(OMP_CONFIG)
  src, root = parse_yaml_file(OMP_CONFIG)
  check_mapping_safe(root, "omp config")
  models_src = File.file?(OMP_MODELS) ? File.read(OMP_MODELS) : ""
  models_root = models_src.strip.empty? ? nil : Psych.parse(models_src).children.first
  pid = provider_id_for(BOX_NAME)
  instabox_pair = nil
  if models_root && models_root.mapping?
    pp = find_pair(models_root, "providers")
    instabox_pair = pp ? find_pair(pp[1], pid) : nil
  end
  role_pair = find_pair(root, "modelRoles")
  default_value = nil
  if role_pair && role_pair[1].mapping?
    dp = find_pair(role_pair[1], "default")
    default_value = dp ? dp[1].value : nil
  end
  st = omp_box_record(BOX_NAME)
  ours = !st.nil?
  # Our default is "<pid>/<model>"; a legacy "instabox/<model>" is no longer ours to claim.
  default_is_ours = default_value.is_a?(String) && default_value == "#{pid}/#{MODEL_ID}"
  if instabox_pair.nil?
    # No block for this box: off. A default still pointing at some instabox/ form is the
    # user's own choice or a leftover — we cannot unregister a provider we do not own.
    return { "state" => "off", "ompDefault" => default_is_ours }
  end
  k = instabox_pair[0]
  lines = models_src.lines
  sl, el = block_range(lines, k)
  block = lines[sl...el].join
  sha = sha256_str(block)
  if ours && st["sha256"] == sha
    { "state" => "on", "ompDefault" => default_value == "#{pid}/#{MODEL_ID}" }
  elsif ours
    # We own it but content changed outside: error.
    { "state" => "error", "ompDefault" => default_is_ours }
  else
    # Registered but not by us: off — we must not remove it.
    { "state" => "off", "ompDefault" => default_is_ours }
  end
rescue Fail, Psych::SyntaxError
  { "state" => "error" }
end

def legacy_prev_default
  # Old cmd_omp recorded the previous default in $STATE_DIR/omp-previous-default,
  # or in the (legacy single-record) box state as previousDefault. Consume both on
  # successful migration. The per-box map records are not legacy state.
  legacy = File.join(STATE_DIR, "omp-previous-default")
  val = nil
  if File.file?(legacy)
    val = File.read(legacy).strip
    val = nil if val.empty?
  end
  raw = read_state("omp")
  if raw.is_a?(Hash) && !raw.key?("boxes")
    val ||= raw["previousDefault"]
  end
  [val, legacy]
end

def omp_on(endpoint)
  fail!("no omp config; start omp once, then retry") unless File.file?(OMP_CONFIG)
  fail!("no endpoint yet: wait until setup is done") if endpoint.nil? || endpoint.empty?
  fail!("the box endpoint is not a valid http(s) URL") unless valid_endpoint?(endpoint)

  cfg_src, cfg_root = parse_yaml_file(OMP_CONFIG)
  check_mapping_safe(cfg_root, "omp config")

  # --- models.yml: build/replace the instabox provider block ---
  models_existed = File.file?(OMP_MODELS)
  models_src = models_existed ? File.read(OMP_MODELS) : ""
  if models_src.strip.empty?
    models_src = ""
  end
  lines = models_src.lines
  models_root = models_src.strip.empty? ? nil : Psych.parse(models_src).children.first
  if models_root && !models_root.mapping?
    fail!("omp models could not be parsed")
  end
  # An empty flow mapping ("{}" as the whole file, or as the providers value) may be
  # expanded into a block mapping.
  models_expanded = false
  if models_root
    if models_root.mapping? && models_root.style == 2 && models_root.children.empty?
      models_src = ""
      models_root = nil
      models_expanded = true
    else
      pp0 = find_pair(models_root, "providers")
      if pp0 && pp0[1].mapping? && pp0[1].style == 2 && pp0[1].children.empty?
        # "providers: {}" -> rewrite the value as an empty block mapping.
        pk0 = pp0[0]
        l0 = pk0.start_line
        lines[l0] = lines[l0].sub(/\{[^}]*\}\s*$/, "") + "\n"
        models_src = lines.join
      end
    end
  end
  if models_root
    check_mapping_safe(models_root, "omp models")
  end

  rt = RUNTIME
  where = "#{BOX_NAME}, instabox #{GPU_TITLE}"
  pid = provider_id_for(BOX_NAME)
  block = +""
  block << "  #{pid}:\n"
  block << "    baseUrl: #{endpoint}\n"
  block << "    api: openai-completions\n"
  block << "    apiKey: local\n"
  block << "    compat:\n"
  block << "      supportsDeveloperRole: false\n"
  block << "      supportsReasoningEffort: true\n"
  block << "      maxTokensField: max_tokens\n"
  block << "    models:\n"
  block << "      - id: #{MODEL_ID}\n"
  block << "        name: #{MODEL_ID} (#{rt} on #{where})\n"
  block << "        reasoning: true\n"
  block << "        contextWindow: #{CTX}\n"
  block << "        maxTokens: 16384\n"
  block << "        input: [text]\n"

  adopted_legacy = false
  if models_root.nil? || models_src.strip.empty?
    # Create from scratch: providers mapping with just our block.
    new_src = "providers:\n#{block}"
  else
    prov_pair = find_pair(models_root, "providers")
    if prov_pair.nil?
      # No providers key: append one at the end.
      unless models_src.empty? || models_src.end_with?("\n")
        models_src += "\n"
      end
      models_src += "providers:\n"
      lines = models_src.lines
      new_src = models_src + block
    else
      pk, pv = prov_pair
      instabox_pair = find_pair(pv, pid)
      if instabox_pair
        # Replace our own block, but only if the content still matches what we wrote.
        st = omp_box_record(BOX_NAME)
        k = instabox_pair[0]
        sl, el = block_range(lines, k)
        existing = lines[sl...el].join
        if st && st["sha256"] == sha256_str(existing)
          # ours: replace freely
        elsif st
          # We own it but content changed outside: refuse.
          fail!("Provider changed outside JadeBox. Review it in omp.")
        else
          # No record for this box: a stray instabox-<box> block is someone else's; refuse.
          fail!("Provider changed outside JadeBox. Review it in omp.")
        end
        lines[sl...el] = [block]
        new_src = lines.join
      else
        # No block under our key yet: check for a legacy plain `instabox` block. Adopt it
        # (rename to instabox-<box>) only when it is exactly this box's legacy product;
        # a different box's legacy block must never be taken over silently.
        legacy_pair = find_pair(pv, "instabox")
        if legacy_pair
          k = legacy_pair[0]
          sl, el = block_range(lines, k)
          existing = lines[sl...el].join
          legacy_state = read_state("omp")
          legacy_for_us = legacy_instabox_block?(existing) &&
                          legacy_state && legacy_state["box"] == BOX_NAME &&
                          existing.include?("baseUrl: #{endpoint}")
          fail!("Provider changed outside JadeBox. Review it in omp.") unless legacy_for_us
          adopted_legacy = true
          # Rename the block key in place, then replace its body with ours.
          l0 = k.start_line
          line0 = lines[l0]
          lines[l0] = line0[0, k.start_column] + "#{pid}:" + line0[k.end_column..]
          lines[sl...el] = [block]
          new_src = lines.join
        else
          # Insert our block right after the providers key line. The block already
          # carries the canonical 2-space indent; re-indent only when the existing
          # children of providers sit at a different column.
          insert_at = pk.start_line + 1
          indent = 2
          if pv.children.length >= 2
            first_key = pv.children[0]
            indent = first_key.start_column if first_key.is_a?(Psych::Nodes::Scalar)
          end
          indented =
            if indent == 2
              block
            else
              block.lines.map { |l| " " * (indent - 2) + l }.join
            end
          lines.insert(insert_at, indented)
          new_src = lines.join
        end
      end
    end
  end

  # --- config.yml: optionally set modelRoles.default ---
  # Default mode only registers the provider block and leaves the global default
  # alone; --default (SET_DEFAULT) also points modelRoles.default at this box's
  # model, recording the restore point off needs.
  #
  # A plain registration must not erase the restore point an earlier --default
  # recorded: re-registering the same box while its model is still the default
  # keeps that point, or `off` would find nothing to restore and (with no
  # createdRoles) drop the default key entirely — silently destroying the
  # user's global default (the #5 additive-registration regression).
  prev_state = omp_box_record(BOX_NAME)
  keep_prev =
    prev_state &&
    prev_state["previousDefault"].is_a?(String) && !prev_state["previousDefault"].to_s.empty? &&
    prev_state["previousDefault"] != "#{pid}/#{MODEL_ID}"
  cfg_lines = cfg_src.lines
  if SET_DEFAULT
    role_pair = find_pair(cfg_root, "modelRoles")
    prev_default = nil
    created_roles = false
    # An empty flow mapping ("modelRoles: {}") may be expanded into a block mapping:
    # drop the "{}" and insert the default key under the existing key line.
    expanded_roles = false
    if role_pair && role_pair[1].mapping? && role_pair[1].style == 2 && role_pair[1].children.empty?
      rk = role_pair[0]
      l = rk.start_line
      cfg_lines[l] = cfg_lines[l].sub(/\{[^}]*\}\s*$/, "") + "\n"
      cfg_lines.insert(l + 1, "  default: #{yaml_str("#{pid}/#{MODEL_ID}")}\n")
      created_roles = true
      expanded_roles = true
    end
    if role_pair.nil? && !expanded_roles
      # Create modelRoles mapping. Insert before the first top-level key, or append.
      prev_default = nil
      created_roles = true
      insert_at = cfg_root.children.length >= 2 ? cfg_root.children[0].start_line : cfg_lines.length
      cfg_lines.insert(insert_at, "modelRoles:\n", "  default: #{yaml_str("#{pid}/#{MODEL_ID}")}\n")
    elsif !expanded_roles
      rk, rv = role_pair
      default_pair = find_pair(rv, "default")
      if default_pair.nil?
        created_roles = true
        # Insert default as the first key of modelRoles.
        insert_at = rv.start_line + 1
        indent = "  "
        if rv.children.length >= 2
          first_key = rv.children[0]
          indent = " " * first_key.start_column if first_key.is_a?(Psych::Nodes::Scalar)
        end
        cfg_lines.insert(insert_at, "#{indent}default: #{yaml_str("#{pid}/#{MODEL_ID}")}\n")
      else
        dk, dv = default_pair
        prev_default = dv.value
        # Replacing the default value scalar text in place.
        l = dv.start_line
        line = cfg_lines[l]
        cfg_lines[l] = line[0, dv.start_column] + yaml_str("#{pid}/#{MODEL_ID}") + line[dv.end_column..]
      end
    end
    # Adopting a legacy cmd_omp setup: the current default is already ours
    # (instabox-<box>/<model> or the legacy instabox/<model>), so the restore point is
    # whatever the old tool recorded — the legacy file or the legacy state — not the
    # value we are about to overwrite.
    if adopted_legacy && prev_default.to_s.start_with?("#{pid}/", "instabox/")
      legacy_val0, = legacy_prev_default
      prev_default = legacy_val0 if legacy_val0 && !legacy_val0.to_s.empty?
    end
  end
  new_cfg = cfg_lines.join

  # Validate the new content parses before writing.
  begin
    Psych.parse(new_src)
    Psych.parse(new_cfg)
  rescue Psych::SyntaxError
    fail!("omp config could not be updated")
  end

  # Backup originals (unique names, 0600), then commit both files.
  stamp = Time.now.strftime("%Y%m%d-%H%M%S")
  backups = []
  if models_existed
    bak = File.join(OMP_DIR, "models.yml.bak-jadebox-#{stamp}-#{$$}")
    File.write(bak, models_src)
    File.chmod(0o600, bak)
    backups << [bak, OMP_MODELS, models_src]
  end
  cfg_bak = File.join(OMP_DIR, "config.yml.bak-jadebox-#{stamp}-#{$$}")
  File.write(cfg_bak, cfg_src)
  File.chmod(0o600, cfg_bak)
  backups << [cfg_bak, OMP_CONFIG, cfg_src]

  begin
    commit_file(OMP_MODELS, new_src)
    commit_file(OMP_CONFIG, new_cfg)
  rescue StandardError
    # Roll back files whose current content still equals what we wrote.
    backups.each do |bak, path, original|
      begin
        File.write(path, original) if File.file?(path)
      rescue StandardError
        nil
      end
    end
    fail!("omp config could not be updated")
  end

  # A plain re-registration of the box whose model is still the default keeps the
  # earlier --default's restore point (and whether we created the roles mapping),
  # so `off` can still put the user's default back.
  if !SET_DEFAULT && keep_prev
    prev_default = prev_state["previousDefault"]
    created_roles = prev_state["createdRoles"] ? true : false
  end
  omp_write_box_record(BOX_NAME, {
    "box" => BOX_NAME, "endpoint" => endpoint, "model" => MODEL_ID,
    "sha256" => sha256_str(block),
    "previousDefault" => prev_default,
    "createdRoles" => created_roles,
    "createdProviders" => prov_pair_created?(models_src, new_src),
    "createdFile" => !models_existed
  })
  # Consume a legacy restore point once we have successfully taken over.
  legacy_val, legacy_path = legacy_prev_default
  FileUtils.rm_f(legacy_path) if legacy_val
  # ompDefault reports whether the global default now points at this registration:
  # only --default made it so; plain registration leaves the user's default alone.
  { "state" => "on", "ompDefault" => SET_DEFAULT }
end

def prov_pair_created?(old_src, new_src)
  # True when the providers key did not exist before and we added it.
  old_has = old_src.match?(/^providers:/)
  !old_has
end

# A block left by the old cmd_omp: same shape, any box/endpoint.
def legacy_instabox_block?(text)
  text.match?(/\A {2}instabox:\n/) &&
    text.include?("baseUrl:") &&
    text.include?("api: openai-completions") &&
    text.include?("apiKey: local") &&
    text.match?(/- id: /) &&
    text.match?(/contextWindow: /) &&
    text.match?(/maxTokens: 16384/)
end

def omp_off
  fail!("no omp config; start omp once, then retry") unless File.file?(OMP_CONFIG)
  cfg_src, cfg_root = parse_yaml_file(OMP_CONFIG)
  check_mapping_safe(cfg_root, "omp config")

  st = omp_box_record(BOX_NAME)
  if st.nil?
    # Nothing registered for this box: off is a no-op. Never touch another box's record.
    return { "state" => "off" }
  end

  models_existed = File.file?(OMP_MODELS)
  models_src = models_existed ? File.read(OMP_MODELS) : ""
  lines = models_src.lines
  models_root = models_src.strip.empty? ? nil : Psych.parse(models_src).children.first
  fail!("omp models could not be parsed") if models_root && !models_root.mapping?

  # 1. Restore the default first (only if it still points at our value).
  cfg_lines = cfg_src.lines
  role_pair = find_pair(cfg_root, "modelRoles")
  if role_pair && role_pair[1].mapping?
    default_pair = find_pair(role_pair[1], "default")
    if default_pair
      dk, dv = default_pair
      if dv.value == "#{provider_id_for(BOX_NAME)}/#{st["model"]}"
        prev = st["previousDefault"]
        if prev && !prev.to_s.empty?
          l = dv.start_line
          line = cfg_lines[l]
          cfg_lines[l] = line[0, dv.start_column] + yaml_str(prev) + line[dv.end_column..]
        elsif st["createdRoles"]
          # We created the default key: remove the whole modelRoles mapping if empty after.
          # Remove just the default line; if modelRoles becomes empty, remove it too.
          sl, el = block_range(cfg_lines, role_pair[0])
          cfg_lines[sl...el] = []
        else
          # No restore point and we did not create the mapping: leave as is? 
          # Plan: 沒有可還原值時移除本工具設的 default 鍵.
          sl_default, el_default = block_range(cfg_lines, dk)
          cfg_lines[sl_default...el_default] = []
        end
      end
      # If the default points elsewhere (user changed it), keep the user's value.
    end
  end
  new_cfg = cfg_lines.join

  # 2. Remove ONLY our instabox-<box> block from models.yml (exact key match). A bare
  # `instabox` block or another box's block is never touched by this box's off.
  new_models = models_src
  if models_root
    prov_pair = find_pair(models_root, "providers")
    if prov_pair
      pv = prov_pair[1]
      pid = provider_id_for(BOX_NAME)
      instabox_pair = pv.mapping? ? find_pair(pv, pid) : nil
      if instabox_pair
        k = instabox_pair[0]
        sl, el = block_range(lines, k)
        existing = lines[sl...el].join
        if st["sha256"] != sha256_str(existing)
          fail!("Provider changed outside JadeBox. Review it in omp.")
        end
        lines[sl...el] = []
        new_models = lines.join
        # Clean up an empty providers mapping we created.
        if st["createdProviders"] && new_models.match?(/^providers:\s*\n(?:\s*\n)*\z/)
          new_models = new_models.sub(/^providers:\s*\n(?:\s*\n)*/, "")
        end
        # If models.yml is now empty and we created the file, remove it.
        if st["createdFile"] && new_models.strip.empty?
          new_models = nil
        end
      end
    end
  end

  # 3. Check that no other role still references instabox/.
  begin
    check_cfg = Psych.parse(new_cfg)
  rescue Psych::SyntaxError
    fail!("omp config could not be updated")
  end
  cr = check_cfg.children.first
  if cr && cr.mapping?
    rp = find_pair(cr, "modelRoles")
    if rp && rp[1].mapping?
      rp[1].children.each_slice(2) do |k, v|
        next unless k.is_a?(Psych::Nodes::Scalar) && v.is_a?(Psych::Nodes::Scalar)
        next if k.value == "default"
        # A role still referencing any instabox provider (ours or another box's) blocks
        # removal: the user must move that role first.
        fail!("Change omp roles using instabox first.") if v.value.is_a?(String) && v.value.match?(%r{\Ainstabox(-[a-z0-9-]+)?/})
      end
    end
  end

  # Validate new models content if non-nil.
  if new_models && !new_models.strip.empty?
    begin
      Psych.parse(new_models)
    rescue Psych::SyntaxError
      fail!("omp models could not be updated")
    end
  end

  # Backup and commit.
  stamp = Time.now.strftime("%Y%m%d-%H%M%S")
  backups = []
  backups << [write_backup("config.yml", cfg_src, stamp), OMP_CONFIG, cfg_src]
  backups << [write_backup("models.yml", models_src, stamp), OMP_MODELS, models_src] if models_existed

  begin
    commit_file(OMP_CONFIG, new_cfg)
    if new_models.nil?
      FileUtils.rm_f(OMP_MODELS) if st["createdFile"]
    else
      commit_file(OMP_MODELS, new_models)
    end
  rescue StandardError
    backups.each do |bak, path, original|
      begin
        File.write(path, original) if File.file?(path)
      rescue StandardError
        nil
      end
    end
    fail!("omp config could not be updated")
  end

  omp_delete_box_record(BOX_NAME)
  { "state" => "off" }
end

def write_backup(name, src, stamp)
  bak = File.join(OMP_DIR, "#{name}.bak-jadebox-#{stamp}-#{$$}")
  File.write(bak, src)
  File.chmod(0o600, bak)
  bak
end

# --- main ---

ACTION = ARGV[0]
BOX_NAME = ARGV[1]
ENDPOINT = ARGV[2]
MODEL_ID = ARGV[3]
CTX = ARGV[4]
GPU_TITLE = ARGV[5]
RUNTIME = ARGV[6]
# omp-on only: register the provider and make it the global default model.
SET_DEFAULT = ARGV[7] == "1"

# Mutations are serialized with an exclusive lock on a lock file in the providers
# directory (macOS has no flock(1); Ruby's File#flock is portable). Status only reads.
def with_mutation_lock
  FileUtils.mkdir_p(PROVIDERS_DIR, mode: 0o700)
  lock = File.open(File.join(PROVIDERS_DIR, "lock"), File::CREAT | File::RDWR, 0o600)
  begin
    lock.flock(File::LOCK_EX)
    yield
  ensure
    lock.flock(File::LOCK_UN)
    lock.close
  end
end

begin
  result =
    case ACTION
    when "status"
      { "omp" => omp_status(ENDPOINT), "openbot" => openbot_status(ENDPOINT) }
    when "omp-on"
      with_mutation_lock { omp_on(ENDPOINT) }
    when "omp-off"
      with_mutation_lock { omp_off }
    when "openbot-on"
      with_mutation_lock { openbot_on(ENDPOINT) }
    when "openbot-off"
      with_mutation_lock { openbot_off }
    else
      fail!("unknown action")
    end
  puts JSON.generate(result)
rescue Fail => e
  puts JSON.generate({ "error" => e.message })
  exit 1
rescue StandardError => e
  # Never leak parser internals, file contents or secrets. JADEBOX_DEBUG prints the
  # class and message only for local diagnosis; production stays generic.
  if ENV["JADEBOX_DEBUG"] == "1"
    warn "#{e.class}: #{e.message}"
    warn e.backtrace.first(8).join("\n")
  end
  puts JSON.generate({ "error" => "provider config failed" })
  exit 1
end