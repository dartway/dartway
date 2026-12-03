import 'dart:math';

import 'package:dartway_core_shared/dartway_core_shared.dart';

import '../context/dw_call_context.dart';

final Random _codeRandom = Random.secure();

/// A random code of [length] digits — what `_requestCode` draws when
/// `DwAuthConfig.generateCode` is unset, or returns `null` for a call. A
/// project's own hook does not call this to fall back to the default: it
/// returns `null` and the framework does, with `codeLength`, so the two
/// cannot disagree. Exported anyway, for the rarer case of a project drawing
/// a code of the same shape somewhere `generateCode` is not — a one-off
/// support tool, say.
String dwRandomCode(int length) =>
    List.generate(length, (_) => _codeRandom.nextInt(10)).join();

/// Sign-in by one-time code, configured by the project.
///
/// The framework owns accounts, identities and session keys, the ticket, its
/// hash, its lifetime and the request limits; the project owns what an
/// identifier looks like ([normalize]), what code a request gets
/// ([generateCode]) and how that code reaches a person ([deliverCode]).
/// **The two are independent** (issue #310): the framework used to infer "do
/// not send" from "the code was not random" — a project whose fixed code also
/// had to be sent (SMS turned on for a default code out of its own settings,
/// say) had no way to say so without working around [deliverCode] entirely.
/// Now [generateCode] only picks the code, [deliverCode] always runs, and
/// "send nowhere" (a test account's fixed code, most often) is a decision
/// [deliverCode] makes for itself.
final class DwAuthConfig {
  const DwAuthConfig({
    required this.normalize,
    required this.deliverCode,
    required this.accountDeletion,
    this.generateCode,
    this.attachDelivery = const {},
    this.allowedDeliveryHints = const {},
    this.onAccountCreated,
    this.beforeCodeSignIn,
    this.onIdentifierChanged,
    this.onAccountDeleting,
    this.onExternalAccountCreated,
    this.linkByVerifiedEmail = false,
    this.linkAcrossProvidersByVerifiedEmail = false,
    this.codeLength = 6,
    this.codeLifetime = const Duration(minutes: 10),
    this.maxAttempts = 5,
    this.maxRequestsPerWindow = 5,
    this.requestWindow = const Duration(minutes: 10),
    this.resendDelay = const Duration(seconds: 60),
    this.keyTouchInterval = const Duration(minutes: 10),
  }) : assert(codeLength >= 4 && codeLength <= 12),
       assert(maxAttempts > 0),
       assert(maxRequestsPerWindow > 0);

  /// Link policies by kind; an absent kind keeps code confirmation.
  final Map<DwIdentifierKind, DwIdentifierLinkPolicy> attachDelivery;

  /// The canonical form of an identifier (`+79991234567`, a lower-cased
  /// e-mail), or `null` when [raw] is not a valid identifier of [kind]
  /// (answered `dw.invalid` on field `identifier`).
  final String? Function(DwIdentifierKind kind, String raw) normalize;

  /// Project-defined preferences accepted on sign-in code requests.
  /// An explicit hint outside this set is refused on `deliveryHint` before
  /// creating a ticket. Null always selects the project default. Read the
  /// accepted preference as [DwCallContext.deliveryHint] in auth hooks.
  final Set<String> allowedDeliveryHints;

  /// Called **always**, whatever [code] is — generated or returned by
  /// [generateCode]. Never log the code.
  ///
  /// Deciding not to send — a store reviewer's or a test account's fixed
  /// code, most often — is this hook's to make, by simply returning without
  /// sending anything; the framework no longer makes that decision for it by
  /// withholding the call.
  ///
  /// **Runs after the ticket's own transaction has committed, not inside
  /// it.** [DwCallContext.db] here is a fresh connection from the pool, not
  /// the one the ticket was written on — this hook may still use `ctx.db`
  /// (and `ctx.transaction` for one of its own, if it writes anything), but
  /// it is not the same transaction, and does not see writes from it that
  /// have not committed (which is none, since it has committed by the time
  /// this runs). The point of the split: a project's `deliverCode` is
  /// typically an HTTP call to a provider, and running it inside the
  /// ticket's transaction — under the identifier's advisory lock — would
  /// hold a pooled connection for as long as that call takes, which is how
  /// one slow provider empties the pool for every caller. **The ticket
  /// exists, and already counts against the limit, before this runs** — so
  /// throwing here (a provider timeout, say) does not undo it: the caller
  /// sees an incident (or a refusal, thrown as [DwRefusalException]) and
  /// waits out [resendDelay] for another attempt, the same as any resend.
  ///
  /// [accountId] is the account [identifier] already belongs to, or `null`
  /// for one no account has yet — the same value [generateCode] was asked
  /// with, so a hook that skips sending for an account's own fixed code can
  /// look that account up again the same way [generateCode] did, without the
  /// two having to agree through anything but this parameter. Looking it up
  /// twice is one lookup with `ctx.memo`.
  final Future<void> Function(
    DwCallContext ctx,
    DwIdentifierKind kind,
    String identifier,
    String code,
    int? accountId,
  )
  deliverCode;

  /// The code this request gets, or `null` to draw [codeLength] random
  /// digits ([dwRandomCode]) — the same fallback whether [generateCode]
  /// itself is unset or is set and returns `null` for this call, so a hook
  /// that fixes the code for a few identifiers and leaves the rest to the
  /// framework does not have to call [dwRandomCode] itself, or hard-code a
  /// length that then disagrees with [codeLength]. A project returns a code
  /// of its own for a fixed one — a store reviewer, a test account, a
  /// default code out of its own settings — and [deliverCode] decides,
  /// independently, whether that code goes anywhere.
  ///
  /// Asked for sign-in codes (`DwRequestCode`) and for the codes of
  /// `DwRequestIdentifierCode` alike. [accountId] is the account [identifier]
  /// already belongs to, or `null` for one no account has yet — not the
  /// caller attaching it, which is `ctx.accountId` where that matters (an
  /// attach request only, `null` for a sign-in).
  final Future<String?> Function(
    DwCallContext ctx,
    DwIdentifierKind kind,
    String identifier,
    int? accountId,
  )?
  generateCode;

  /// Runs in the transaction that creates an account for an identifier: the
  /// place to insert the project's profile. [origin] says who created it — a
  /// sign-in, with what the client sent with the code
  /// ([DwSignInOrigin.registration]), or a tool through
  /// `DwAccountService.ensure` ([DwToolOrigin]), which has accepted nothing
  /// on anyone's behalf.
  ///
  /// Refusing here refuses the sign-in, and nothing is created.
  final Future<void> Function(
    DwCallContext ctx,
    int accountId,
    DwIdentifierKind kind,
    String identifier,
    DwAccountOrigin origin,
  )?
  onAccountCreated;

  /// Checks project admission after a correct sign-in code and account lookup,
  /// before a session key is issued, for existing and new accounts alike.
  /// Runs in the verification transaction under account/identifier locks.
  /// Refusing rolls back ticket consumption and any newly created account.
  /// Lock the project admission row here; withdrawal changes that row first and
  /// calls `ctx.accounts.revokeKeys` after it, in the same transaction
  /// (`revokeKeys` takes no account lock, so the reverse order can leave a key
  /// issued in between). Do not
  /// perform outbound effects: the transaction may retry. This hook does not
  /// handle external-provider sign-in or identifier attachment.
  final Future<void> Function(
    DwCallContext ctx,
    int accountId,
    DwIdentifierKind kind,
    String identifier,
  )?
  beforeCodeSignIn;

  /// Runs in the transaction that changes an existing account's identifiers
  /// through the framework — `DwConfirmIdentifier`, `DwConfirmIdentifierLink`, and
  /// `DwAccountService.updateIdentifiers` / `moveIdentities` /
  /// `removeIdentities` — once per account
  /// and identifier affected, after the change: the place to mirror an
  /// identifier into the project's own rows. Throwing (or refusing) undoes the
  /// change. A batch edit finishes every identity write before its hook loop.
  ///
  /// Not called for the identity an account is created with
  /// ([onAccountCreated] sees it), nor when a sign-in merely confirms an
  /// identifier the account already has. The framework publishes nothing
  /// about identifiers; publishing is the hook's to do.
  final Future<void> Function(DwCallContext ctx, DwIdentifierChange change)?
  onIdentifierChanged;

  /// Runs in the transaction that creates an account for an identity an
  /// external provider proved (`google`, `apple` —
  /// `DwAccountService.signInWithExternalIdentity`), where
  /// [DwAuthConfig.onAccountCreated] runs for an identifier a code reached:
  /// the place to insert the project's profile from what the provider told
  /// about the person. [registration] is what the app sent with the sign-in.
  ///
  /// Required to sign in externally at all: without it such a sign-in throws,
  /// rather than leaving an account no project row belongs to.
  final Future<void> Function(
    DwCallContext ctx,
    int accountId,
    String provider,
    String subject,
    Map<String, String> registration,
  )?
  onExternalAccountCreated;

  /// Runs in the transaction that deletes an account (`DwDeleteMyAccount`,
  /// `DwAccountService.deleteAccount`), before the framework removes what it
  /// keeps: the place to delete — or anonymise — the project's rows of
  /// [accountId]. A row referencing `dw_account` without `ON DELETE CASCADE`
  /// must go here, or the deletion fails. Throwing (or refusing) keeps the
  /// account.
  final Future<void> Function(DwCallContext ctx, int accountId)?
  onAccountDeleting;

  /// Whether one verified e-mail address links a provider identity
  /// (`google`, `apple` — `DwAccountService.signInWithExternalIdentity`) and
  /// an e-mail identity into one account, in either order. Off by default.
  ///
  /// **Provider after e-mail.** The **first** sign-in of a provider identity
  /// may attach to an existing account instead of creating a new one, when
  /// the token says its e-mail is verified and an `email` identity of that
  /// normalized address already belongs to an account. The provider identity
  /// is attached to that account, `onIdentifierChanged` runs
  /// ([DwIdentifierChangeCause.linked]) instead of [onExternalAccountCreated],
  /// and the answered session is not a new account. The e-mail's own
  /// verification is untouched, and matching does not require it: an e-mail
  /// sign-in already joins an account whose `email` identity `verified_at`
  /// is unset (`DwAccountService.ensure` — a seed, an admin bootstrap) the
  /// same way, so a provider's proof of the same address is held to no
  /// higher a bar. A token whose e-mail is not verified, or that carries
  /// none, never links — this is not a fallback to try, it is a
  /// precondition. Nor does it link when the matched account already holds a
  /// *different* identity of this same provider — see the risk below.
  ///
  /// **E-mail after provider.** Every provider sign-in keeps, with the
  /// provider identity, the normalized address its token proved verified
  /// (cleared when the token proves none, or this option is off). An e-mail
  /// code sign-in to an address no `email` identity holds attaches the new
  /// `email` identity, verified, to the account whose provider identities
  /// proved that address — `onIdentifierChanged` runs
  /// ([DwIdentifierChangeCause.linked]) instead of [onAccountCreated], and
  /// the answered session is not a new account. When provider identities of
  /// two or more accounts proved the same address, it is ambiguous: the code
  /// creates a new account, as with the option off, and a warning is logged.
  /// Kept with the provider identity rather than as an `email` identity of
  /// its own, it never brings back an address its owner removed, and adds no
  /// identity nobody confirmed by code.
  ///
  /// Both directions run under the advisory lock of the e-mail identifier, so
  /// an e-mail sign-in and a provider's first sign-in for the same address,
  /// at once, make one account.
  ///
  /// **Why opt-in.** A provider's "verified" means "verified at the moment
  /// that provider's account was created", not "verified now" — a Google
  /// account's e-mail can be a custom domain the person later let lapse,
  /// which someone else then registers; that new owner's Google sign-in would
  /// still carry `email_verified: true` for an address they do not otherwise
  /// control here, and linking would hand them somebody else's account. The
  /// one narrowing this option does apply on its own: a match is refused when
  /// the target account already has a *different* identity of the same
  /// provider — the shape that exact takeover would have, an unrelated Google
  /// account signing in for the first time under this provider and landing on
  /// somebody else's e-mail. It is not a defence against a provider identity
  /// created before this option was turned on, or against a first sign-in
  /// with a provider the account has never used. The other direction carries
  /// the same trade turned around: whoever receives the address's mail now
  /// signs in by code to the account a provider proved the address for. Turning this on is a
  /// project deciding the remaining trade is worth the account its members
  /// would otherwise get twice.
  final bool linkByVerifiedEmail;

  /// Also consider addresses verified by other providers on a first external
  /// sign-in. Requires [linkByVerifiedEmail]. Ambiguous ownership or an
  /// existing different subject of this provider refuses the new identity.
  final bool linkAcrossProvidersByVerifiedEmail;

  /// Who may delete an account — required, because either default was wrong
  /// for someone. The framework used to answer `DwDeleteMyAccount` for every
  /// project, and two of them learned it had become live only when a pin
  /// moved; each then refused it from [onAccountDeleting], which also refused
  /// the operator's own deletions.
  final DwAccountDeletion accountDeletion;

  /// Digits in a delivered code.
  final int codeLength;
  final Duration codeLifetime;

  /// Wrong codes accepted per ticket before it is dead.
  final int maxAttempts;

  /// Code requests per identifier within [requestWindow].
  final int maxRequestsPerWindow;
  final Duration requestWindow;

  /// Minimum time between two code requests for one identifier; announced to
  /// the client as `DwCodeTicket.resendAfter` and enforced.
  /// Zero disables this delay; [maxRequestsPerWindow] still applies.
  final Duration resendDelay;

  /// `last_used_at` of a session key is written at most once per this
  /// interval, not on every call, and always on the key's first use.
  final Duration keyTouchInterval;
}

/// Who created an account: the argument of `DwAuthConfig.onAccountCreated`.
sealed class DwAccountOrigin {
  const DwAccountOrigin();

  /// A sign-in by one-time code to an identifier without an account.
  const factory DwAccountOrigin.signIn(Map<String, String> registration) =
      DwSignInOrigin;

  /// `DwAccountService.ensure`: a seed, an admin bootstrap, an import.
  const factory DwAccountOrigin.tool() = DwToolOrigin;
}

/// An account created by signing in.
final class DwSignInOrigin extends DwAccountOrigin {
  const DwSignInOrigin(this.registration);

  /// What the client sent with the code (`DwVerifyCode.registration`) — the
  /// project's sign-up fields; empty when it sent none.
  final Map<String, String> registration;

  @override
  String toString() => 'DwSignInOrigin(${registration.keys.join(', ')})';
}

/// An account created by `DwAccountService.ensure`, outside any sign-in.
final class DwToolOrigin extends DwAccountOrigin {
  const DwToolOrigin();

  @override
  String toString() => 'DwToolOrigin()';
}

/// Why an account's identifiers changed.
enum DwIdentifierChangeCause {
  /// Trusted backend code edited identifiers through updateIdentifiers.
  updated,

  /// The account's owner confirmed a code or an account-bound link.
  confirmed,

  /// `DwAccountService.moveIdentities` moved it between accounts.
  moved,

  /// `DwAccountService.removeIdentities` removed it.
  removed,

  /// One verified e-mail address joined two identities into one account
  /// (`DwAuthConfig.linkByVerifiedEmail`), in either direction: a provider
  /// identity's first sign-in matched an existing account's `email`
  /// identity and was attached to it ([DwIdentifierChange.provider] set), or
  /// an e-mail code sign-in matched the address a provider identity's token
  /// proved and its `email` identity was attached to that account
  /// ([DwIdentifierChange.kind] set) — either instead of creating a new
  /// account. Distinct from [confirmed]: no code was confirmed for this
  /// account's own request; a sign-in's proof of the address stood in.
  linked,
}

/// One identifier of one account changed: the argument of
/// `DwAuthConfig.onIdentifierChanged`. The identifier is a code identifier
/// ([kind] set, [provider] `null`) or a provider identity ([provider] set,
/// [kind] `null`) — exactly one of the two.
///
/// [previous] is the value the account had and [current] the value it has:
/// an attached identifier has no [previous], a removed one no [current], a
/// replaced one both. A move is two changes — removed from the account it
/// left, attached to the account it joined.
final class DwIdentifierChange {
  const DwIdentifierChange({
    required this.accountId,
    this.kind,
    this.provider,
    required this.cause,
    this.previous,
    this.current,
  }) : assert(previous != null || current != null),
       assert(
         (kind == null) != (provider == null),
         'DwIdentifierChange needs exactly one of kind or provider',
       );

  final int accountId;
  final DwIdentifierKind? kind;
  final String? provider;
  final DwIdentifierChangeCause cause;
  final String? previous;
  final String? current;

  /// Without the values: an identifier is personal data, and a change is the
  /// kind of thing that ends up in a log line.
  @override
  String toString() =>
      'DwIdentifierChange(account $accountId, ${provider ?? kind!.name}, '
      '${cause.name})';
}

/// Who may delete an account ([DwAuthConfig.accountDeletion]).
enum DwAccountDeletion {
  /// A signed-in member deletes their own account with `DwDeleteMyAccount` —
  /// what an app store asks of an app people sign up in.
  byMember,

  /// Only server code deletes accounts (`ctx.accounts.deleteAccount`);
  /// `DwDeleteMyAccount` is refused `dw.forbidden`.
  byOperator,
}

/// Project-owned link destination and delivery for attaching an identifier.
/// No request can downgrade this policy to a code. Delivery runs after commit.
final class DwIdentifierLinkPolicy {
  DwIdentifierLinkPolicy({
    required this.urlTemplate,
    required this.deliverLink,
    this.replace = false,
    this.lifetime = const Duration(hours: 24),
  }) {
    if (lifetime <= Duration.zero ||
        '{token}'.allMatches(urlTemplate).length != 1) {
      throw ArgumentError(
        'A link policy needs a positive lifetime and one token placeholder',
      );
    }
    final uri = Uri.tryParse(urlTemplate.replaceAll('{token}', 'token'));
    if (uri == null ||
        !uri.hasScheme ||
        uri.userInfo.isNotEmpty ||
        {'javascript', 'data', 'file'}.contains(uri.scheme) ||
        ((uri.scheme == 'https' || uri.scheme == 'http') && uri.host.isEmpty)) {
      throw ArgumentError(
        'A link policy needs an absolute trusted URL without user information',
      );
    }
  }

  final String urlTemplate;
  final Duration lifetime;
  final bool replace;

  /// Never log the link or include it in provider-error diagnostics.
  final Future<void> Function(
    DwCallContext ctx,
    DwIdentifierKind kind,
    String identifier,
    Uri link,
  )
  deliverLink;
}
