import { canMarkDidNotStart, departureState } from '@/lib/departure'

/**
 * Which buttons an employment period offers on the profile. The database
 * refuses the same things (migrations 0010, 0040, 0108, 0145); this keeps the
 * page from offering them. A closed record — former or did not start — is
 * only ever corrected.
 */
export type ActionPeriod = {
  status: string
  start_date: string
  end_date: string | null
  transferred_to_period_id: string | null
}

export type ActionRights = {
  /** employment.edit in the period's company */
  editEmployment: boolean
  /** departure.start in the period's company */
  startDeparture: boolean
}

export type EmploymentActions = {
  correct: boolean
  scheduleChange: boolean
  transfer: boolean
  confirmFirstDay: boolean
  didNotStart: boolean
  scheduleDeparture: boolean
  cancelDeparture: boolean
  markAsFormer: boolean
}

const NONE: EmploymentActions = {
  correct: false,
  scheduleChange: false,
  transfer: false,
  confirmFirstDay: false,
  didNotStart: false,
  scheduleDeparture: false,
  cancelDeparture: false,
  markAsFormer: false,
}

export function employmentActions(period: ActionPeriod, today: string, rights: ActionRights): EmploymentActions {
  const state = departureState(period)
  if (state === 'former' || state === 'did_not_start') {
    return { ...NONE, correct: rights.editEmployment }
  }
  const edit = rights.editEmployment
  const depart = rights.startDeparture
  const transferring = period.transferred_to_period_id !== null
  const departing = state === 'departing' && !transferring
  const started = period.status === 'active' && period.start_date <= today
  return {
    correct: edit,
    scheduleChange: edit,
    transfer: edit && !transferring,
    confirmFirstDay: edit && period.status === 'pre_start' && period.start_date <= today,
    didNotStart: edit && canMarkDidNotStart(period, today),
    scheduleDeparture: depart && state === 'employed',
    cancelDeparture: depart && departing && (period.status === 'active' || period.status === 'pre_start'),
    markAsFormer: depart && departing && started,
  }
}
