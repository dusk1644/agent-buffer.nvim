local M = {}

-- bufnr -> { job_id, token, profile, status, exit_code, cwd, started_at }
M.buffers = {}

local last_focused
local last_focused_by_profile = {}
local focus_seq = 0
local focus_order = {}

---Record that an Agent buffer was just focused (called on BufEnter / WinEnter / open).
---@param bufnr integer
function M.focus(bufnr)
  focus_seq = focus_seq + 1
  focus_order[bufnr] = focus_seq
  last_focused = bufnr
  local meta = M.buffers[bufnr]
  if meta and meta.profile then
    last_focused_by_profile[meta.profile] = bufnr
  end
end

---Monotonic focus sequence number for an Agent buffer (0 if never focused).
---@param bufnr integer
---@return integer
function M.focused_at(bufnr)
  return focus_order[bufnr] or 0
end

---最近聚焦过的 Agent Buffer（可能已失效或已退出，调用方自行校验）。
---@param profile? string 给了就只在该 profile 内找
---@return integer|nil
function M.last_focused(profile)
  if profile == nil then
    return last_focused
  end
  return last_focused_by_profile[profile]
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
  if last_focused == bufnr then
    last_focused = nil
  end
  for profile, focused in pairs(last_focused_by_profile) do
    if focused == bufnr then
      last_focused_by_profile[profile] = nil
    end
  end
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
---@param opts? { profile?: string, only_running?: boolean, prefer_listed?: boolean }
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

---Most recently started live Agent buffer across all profiles (deterministic tie-break by bufnr).
---@return integer|nil
function M.find_latest_alive_any()
  return find_latest({ only_running = true })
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