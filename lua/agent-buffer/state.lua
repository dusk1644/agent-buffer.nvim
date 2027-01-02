local M = {}

M.BUSY_WINDOW_MS = 2000

-- bufnr -> { job_id, token, profile, status, exit_code, cwd, started_at }
M.buffers = {}

---Return true when an Agent buffer has emitted terminal output within `M.BUSY_WINDOW_MS`.
---@param meta table|nil
---@param now? integer
---@return boolean
function M.is_busy(meta, now)
  if type(meta) ~= "table" or meta.status ~= "running" or type(meta.last_output_at) ~= "number" then
    return false
  end
  now = now or (vim.uv and vim.uv.now() or (os.time() * 1000))
  return (now - meta.last_output_at) < M.BUSY_WINDOW_MS
end

local focus_seq = 0
local focus_order = {}

---Record that an Agent buffer was just focused (called on BufEnter / WinEnter / open).
---@param bufnr integer
function M.focus(bufnr)
  focus_seq = focus_seq + 1
  focus_order[bufnr] = focus_seq
end

---Monotonic focus sequence number for an Agent buffer (0 if never focused).
---@param bufnr integer
---@return integer
function M.focused_at(bufnr)
  return focus_order[bufnr] or 0
end

---最近聚焦过的存活 Agent Buffer（从 focus_order 实时计算，首个退出后自动回落到次近焦点）。
---@param profile? string 给了就只在该 profile 内找
---@param opts? { only_listed?: boolean }
---@return integer|nil
function M.last_focused(profile, opts)
  local only_listed = type(opts) == "table" and opts.only_listed == true
  local best_buf, best_seq = nil, 0
  for bufnr, seq in pairs(focus_order) do
    local meta = M.buffers[bufnr]
    if
      meta
      and M.is_running(bufnr)
      and (profile == nil or meta.profile == profile)
      and (not only_listed or vim.bo[bufnr].buflisted)
    then
      if seq > best_seq then
        best_buf, best_seq = bufnr, seq
      end
    end
  end
  return best_buf
end

function M.set(bufnr, data)
  M.buffers[bufnr] = vim.tbl_extend("force", M.buffers[bufnr] or {}, data or {})
end

function M.get(bufnr)
  return M.buffers[bufnr]
end

---Single canonical check for whether a buffer currently hosts a live running Agent process.
---@param bufnr integer|nil
---@return boolean
function M.is_running(bufnr)
  local meta = bufnr and M.buffers[bufnr]
  return meta ~= nil
    and meta.status == "running"
    and meta.job_id ~= nil
    and vim.api.nvim_buf_is_valid(bufnr)
end

function M.del(bufnr)
  M.buffers[bufnr] = nil
end

---清理某个 Buffer 的元数据与 `vim.b` 变量（Buffer 失效/删除时调用）。
---@param bufnr integer
function M.clear(bufnr)
  M.del(bufnr)
  M.forget(bufnr)
  if vim.api.nvim_buf_is_valid(bufnr) then
    vim.b[bufnr].agent_buffer = nil
  end
end

---从「最近聚焦」记录里摘掉一个 Buffer。
---@param bufnr integer
function M.forget(bufnr)
  focus_order[bufnr] = nil
end

---Buffer 已失效时，删除残留状态表项。
function M.prune()
  for bufnr in pairs(M.buffers) do
    if not vim.api.nvim_buf_is_valid(bufnr) then
      M.buffers[bufnr] = nil
      M.forget(bufnr)
    end
  end
end

---Find the most recently started valid Agent buffer matching optional profile/status/listing criteria.
---@param opts? { profile?: string, only_running?: boolean, prefer_listed?: boolean, only_listed?: boolean }
---@return integer|nil
local function find_latest(opts)
  opts = opts or {}
  local best_buf, best_time = nil, -1
  local fallback_buf, fallback_time = nil, -1
  for bufnr, info in pairs(M.buffers) do
    if
      vim.api.nvim_buf_is_valid(bufnr)
      and (not opts.profile or info.profile == opts.profile)
      and (not opts.only_running or info.status == "running")
      and (not opts.only_listed or vim.bo[bufnr].buflisted)
    then
      local t = info.started_at or 0
      if not opts.prefer_listed or vim.bo[bufnr].buflisted then
        if t > best_time or (t == best_time and (best_buf == nil or bufnr > best_buf)) then
          best_buf, best_time = bufnr, t
        end
      else
        if t > fallback_time or (t == fallback_time and (fallback_buf == nil or bufnr > fallback_buf)) then
          fallback_buf, fallback_time = bufnr, t
        end
      end
    end
  end
  return best_buf or fallback_buf
end

function M.find_latest_alive(profile)
  return find_latest({ profile = profile, only_running = true, prefer_listed = true })
end

---Most recently started listed foreground Agent buffer for `profile` (never hijacks unlisted background helpers/daemons).
---@param profile? string
---@return integer|nil
function M.find_latest_alive_listed(profile)
  return find_latest({ profile = profile, only_running = true, only_listed = true })
end

---Most recently started listed foreground Agent buffer across all profiles.
---@return integer|nil
function M.find_latest_alive_any_listed()
  return find_latest({ only_running = true, only_listed = true })
end

---Snapshot list of valid tracked buffers (returns `{ bufnr, meta }[]` so callers never mutate `M.buffers`).
---@return { bufnr: integer, meta: table }[]
function M.entries()
  local out = {}
  for bufnr, meta in pairs(M.buffers) do
    if vim.api.nvim_buf_is_valid(bufnr) then
      out[#out + 1] = { bufnr = bufnr, meta = meta }
    end
  end
  return out
end

---Find the buffer matching a launch token.
---@param token string|nil
---@param only_running? boolean
---@return integer|nil
function M.find_by_token(token, only_running)
  if type(token) ~= "string" or token == "" then
    return nil
  end
  for bufnr, meta in pairs(M.buffers) do
    if meta.token == token then
      if not only_running or M.is_running(bufnr) then
        return bufnr
      end
    end
  end
  return nil
end

---Most recently started valid Agent buffer for `profile` (including exited buffers still kept in Neovim).
---@param profile string
---@return integer|nil
function M.find_latest_any(profile)
  return find_latest({ profile = profile })
end

return M