import { z } from 'zod'
import { cleanJobTitle, jobTitleProblem } from '@/lib/jobTitle'
import { locationName } from '@/lib/employeeLocations'

/**
 * The hiring request form's fields, checked before anything is sent.
 * Decision D15 (migration 0117): the department and the hiring manager are
 * required — the database refuses a submitted request without them, with the
 * same words — and location and employment type are recorded when given.
 */

export const requestFormInput = z.object({
  companyId: z.string().uuid('Choose a company.'),
  title: z
    .string()
    .max(120)
    .transform(cleanJobTitle)
    .superRefine((value, ctx) => {
      const problem = jobTitleProblem(value)
      if (problem) ctx.addIssue({ code: z.ZodIssueCode.custom, message: problem })
    }),
  reason: z.string().trim().max(2000, 'Keep the reason under 2000 characters.'),
  headcount: z.coerce.number().int().min(1, 'Headcount must be at least 1.'),
  targetStartDate: z.union([z.literal(''), z.string().regex(/^\d{4}-\d{2}-\d{2}$/, 'Choose a valid start date.')]),
  departmentId: z.string().uuid('Choose the department this hire is for.'),
  hiringManagerId: z.string().uuid('Choose the hiring manager for this hire.'),
  // HR, 26 Nov: where the position is based, typed in (Skopje, Struga, Vilnius…); optional.
  locationName: z.union([z.literal(''), locationName]),
  employmentTypeKey: z.string().max(40),
})

export type RequestFormInput = z.infer<typeof requestFormInput>

/** The capabilities that let someone file a hiring request — the same three the database insert rule (0136) accepts. */
const REQUEST_CAPABILITIES = ['jobs.request', 'jobs.edit', 'jobs.approve'] as const

type Company = { id: string; name: string }

/** Only the companies where the signed-in person may request a hire. */
export function requestableCompanies<C extends Company>(
  companies: readonly C[],
  can: (companyId: string, capability: string) => boolean,
): C[] {
  return companies.filter((c) => REQUEST_CAPABILITIES.some((cap) => can(c.id, cap)))
}

/** The company a new request starts on: the first one they may request for, or none. */
export function defaultRequestCompany(requestable: readonly Company[]): string {
  return requestable[0]?.id ?? ''
}

/** Said beside Department when the chosen company has none to pick. */
export function noDepartmentsHint(companyName: string): string {
  return `${companyName} has no departments yet — pick another company or ask an admin to add one.`
}
