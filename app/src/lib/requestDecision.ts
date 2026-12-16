/**
 * Who may Approve / Request changes / Reject a hiring request — the
 * database's rule (app.can_act_on_task, app.decide_task; 0104, 0138, 0143)
 * mirrored so the buttons show only to someone the server would let through.
 * The server re-checks every decision; this only keeps the buttons honest.
 */
export type DecisionStep = {
  subject_id: string
  round: number
  position: number
  status: string
  approver_id: string | null
  capability: string | null
}
export type DecisionRequest = { status: string; requested_by: string | null; company_id: string }
export type DecisionViewer = {
  personId: string | null
  isAdmin: boolean
  can: (companyId: string, capability: string) => boolean
}

/** The step waiting for a decision per request: the latest round's lowest open position (app.current_task). */
export function currentOpenSteps(rows: readonly DecisionStep[]): Record<string, DecisionStep> {
  const latestRound = new Map<string, number>()
  for (const r of rows) latestRound.set(r.subject_id, Math.max(latestRound.get(r.subject_id) ?? r.round, r.round))
  const out: Record<string, DecisionStep> = {}
  for (const r of rows) {
    if (r.status !== 'open' || r.round !== latestRound.get(r.subject_id)) continue
    const seen = out[r.subject_id]
    if (!seen || r.position < seen.position) out[r.subject_id] = r
  }
  return out
}

/**
 * True when the viewer can decide the request's current step. `listedForMe`
 * is the server's own answer from My approvals (it covers standing in for an
 * absent approver, which the client cannot see).
 */
export function mayDecideRequest(
  request: DecisionRequest,
  step: DecisionStep | null | undefined,
  viewer: DecisionViewer,
  listedForMe = false,
): boolean {
  if (request.status !== 'submitted' || !step || step.status !== 'open') return false
  if (viewer.isAdmin || listedForMe) return true
  if (viewer.personId !== null && request.requested_by === viewer.personId) return false
  if (step.approver_id !== null && step.approver_id === viewer.personId) return true
  return step.capability !== null && viewer.can(request.company_id, step.capability)
}
