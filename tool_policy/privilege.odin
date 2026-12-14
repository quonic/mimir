package tool_policy

// The startup warning that a front end shows when process_is_privileged reports true.
PRIVILEGED_PROCESS_WARNING ::
	"Warning: Mimir is running as root or as an elevated administrator. Every command that " +
	"the agent runs has full privileges, and the privilegeEscalation setting cannot limit " +
	"them. Run Mimir as a normal user."
