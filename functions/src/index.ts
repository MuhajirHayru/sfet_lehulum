/**
 * sfet_lehulum Cloud Functions entry point.
 *
 * User-facing callables enforce App Check; admin callables rely on the
 * `admin` custom claim (App Check is not enforced there because the
 * dashboard is a web app that cannot pass the app attestation).
 */
export {
  registerAccount,
  getAccessGrant,
  updateMyProfile,
  enrollDeviceSecret,
  issueDeviceToken,
  completePasswordChange,
} from "./users";
export {
  listUsers,
  getUser,
  blockUser,
  unblockUser,
  resetUserPassword,
  updateUser,
  deleteUser,
  approveDeviceChange,
  rejectDeviceChange,
  unbindDevice,
  approveAccess,
  revokeAccess,
  extendTrial,
  assignPlan,
  setPaymentStatus,
  savePlan,
  deletePlan,
  listPlans,
  getOverview,
  listAuditLog,
} from "./admin";
