# frozen_string_literal: true

class StatusReachFinder
  # @param [Status] status
  # @param [Hash] options
  # @option options [Boolean] :unsafe
  def initialize(status, options = {})
    @status  = status
    @options = options
  end

  def inboxes
    (reached_account_inboxes + followers_inboxes + relay_inboxes + nolocal_friend_inboxes).uniq
  end

  def inboxes_for_misskey
    if banned_domains_for_misskey.empty?
      []
    else
      (reached_account_inboxes_for_misskey + followers_inboxes_for_misskey).uniq
    end
  end

  def inboxes_for_friend
    (reached_account_inboxes_for_friend + followers_inboxes_for_friend + friend_inboxes).uniq
  end

  def inboxes_for_limited
    DeliveryFailureTracker.without_unavailable(
      @status.mentioned_accounts.where.not(domain: nil).pluck(:inbox_url).compact.uniq
    )
  end

  def inboxes_diff_for_sending_domain_block
    (reached_account_inboxes_for_sending_domain_block + followers_inboxes_for_sending_domain_block).uniq
  end

  def all_inboxes
    (inboxes + inboxes_for_misskey + inboxes_for_friend).uniq
  end

  private

  def reached_account_inboxes
    reject_domains = @status.limited_visibility? ? banned_domains : banned_domains + friend_domains
    scope = Account.where(id: reached_account_ids).where.not(domain: reject_domains)
    inboxes_without_suspended_for(scope)
  end

  def reached_account_inboxes_for_misskey
    scope = Account.where(id: reached_account_ids, domain: banned_domains_for_misskey - friend_domains)
    inboxes_without_suspended_for(scope)
  end

  def reached_account_inboxes_for_friend
    scope = Account.where(id: reached_account_ids, domain: friend_domains)
    inboxes_without_suspended_for(scope)
  end

  def reached_account_inboxes_for_sending_domain_block
    scope = Account.where(id: reached_account_ids, domain: banned_domains_of_status(@status))
    inboxes_without_suspended_for(scope)
  end

  def reached_account_ids
    # When the status is a reblog, there are no interactions with it
    # directly, we assume all interactions are with the original one

    if @status.reblog?
      [reblog_of_account_id]
    elsif @status.limited_visibility?
      [mentioned_account_ids]
    else
      [
        replied_to_account_id,
        reblog_of_account_id,
        quote_of_account_id,
        mentioned_account_ids,
        reblogs_account_ids,
        quotes_account_ids,
        favourites_account_ids,
        replies_account_ids,
      ].tap do |arr|
        arr.flatten!
        arr.compact!
        arr.uniq!
      end
    end
  end

  def replied_to_account_id
    @status.in_reply_to_account_id if distributable?
  end

  def quote_of_account_id
    @status.quote&.quoted_account_id
  end

  def reblog_of_account_id
    @status.reblog.account_id if @status.reblog?
  end

  def mentioned_account_ids
    @status.mentions.pluck(:account_id)
  end

  # Beware: Quotes can be created without the author having had access to the status
  def quotes_account_ids
    @status.quotes.pluck(:account_id) if distributable? || unsafe?
  end

  # Beware: Reblogs can be created without the author having had access to the status
  def reblogs_account_ids
    @status.reblogs.rewhere(deleted_at: [nil, @status.deleted_at]).pluck(:account_id) if distributable? || unsafe?
  end

  # Beware: Favourites can be created without the author having had access to the status
  def favourites_account_ids
    @status.favourites.pluck(:account_id) if distributable? || unsafe?
  end

  # Beware: Replies can be created without the author having had access to the status
  def replies_account_ids
    @status.replies.pluck(:account_id) if distributable? || unsafe?
  end

  def followers_inboxes
    scope = followers_scope
    inboxes_without_suspended_for(scope)
  end

  def followers_inboxes_for_misskey
    if @status.in_reply_to_local_account? && distributable?
      @status.account.followers.or(@status.thread.account.followers.not_domain_blocked_by_account(@status.account)).where(domain: banned_domains_for_misskey - friend_domains).inboxes
    elsif @status.direct_visibility? || @status.limited_visibility?
      []
    else
      @status.account.followers.where(domain: banned_domains_for_misskey - friend_domains).inboxes
    end
  end

  def followers_inboxes_for_friend
    if @status.in_reply_to_local_account? && distributable?
      @status.account.followers.or(@status.thread.account.followers.not_domain_blocked_by_account(@status.account)).where(domain: friend_domains).inboxes
    elsif @status.direct_visibility? || @status.limited_visibility?
      []
    else
      @status.account.followers.where(domain: friend_domains).inboxes
    end
  end

  def followers_inboxes_for_sending_domain_block
    @status.account.followers.where(domain: banned_domains_of_status(@status)).inboxes
  end

  def relay_inboxes
    if @status.public_visibility?
      Relay.enabled.for_account(@status.account_id).pluck(:inbox_url)
    else
      []
    end
  end

  def friend_inboxes
    if @status.distributable_friend?
      DeliveryFailureTracker.without_unavailable(FriendDomain.distributables.where(delivery_local: true).where.not(domain: AccountDomainBlock.where(account: @status.account).select(:domain)).pluck(:inbox_url))
    else
      []
    end
  end

  def nolocal_friend_inboxes
    if @status.public_visibility?
      DeliveryFailureTracker.without_unavailable(FriendDomain.distributables.where(delivery_local: false).where.not(domain: AccountDomainBlock.where(account: @status.account).select(:domain)).pluck(:inbox_url))
    else
      []
    end
  end

  def distributable?
    @status.public_visibility? || @status.unlisted_visibility? || @status.public_unlisted_visibility?
  end

  def unsafe?
    @options[:unsafe]
  end

  def friend_domains
    return @friend_domains if defined?(@friend_domains)

    @friend_domains = FriendDomain.deliver_locals.pluck(:domain)
    @friend_domains -= UnavailableDomain.where(domain: @friend_domains).pluck(:domain)
  end

  def banned_domains
    return @banned_domains if @banned_domains

    domains = banned_domains_of_status(@status)
    domains += banned_domains_of_status(@status.reblog) if @status.reblog? && @status.reblog.local?
    @banned_domains = domains.uniq + banned_domains_for_misskey
  end

  def banned_domains_of_status(status)
    return [] unless status.sending_sensitive?
    return @banned_domains_of_status if defined?(@banned_domains_of_status) && status.id == @status.id

    blocks = DomainBlock.where(domain: nil)
    blocks = blocks.or(DomainBlock.where(reject_send_sensitive: true)) if status.sending_sensitive?
    domains = blocks.pluck(:domain).uniq

    @banned_domains_of_status = domains if status.id == @status.id
    domains
  end

  def banned_domains_for_misskey
    return @banned_domains_for_misskey if defined?(@banned_domains_for_misskey)

    return @banned_domains_for_misskey = [] unless @status.sending_maybe_compromised_privacy? || (@status.reblog? && @status.reblog.sending_maybe_compromised_privacy?)

    domains = banned_domains_for_misskey_of_status(@status)
    domains += banned_domains_for_misskey_of_status(@status.reblog) if @status.reblog? && @status.reblog.local?
    @banned_domains_for_misskey = domains.uniq
  end

  def banned_domains_for_misskey_of_status(status)
    return [] if status.public_searchability?

    from_info = InstanceInfo.where(software: InstanceInfo::INVALID_SUBSCRIPTION_SOFTWARES).pluck(:domain)
    from_domain_block = DomainBlock.where(detect_invalid_subscription: true).pluck(:domain)
    (from_info + from_domain_block).uniq
  end

  def followers_scope
    if @status.in_reply_to_local_account? && distributable?
      @status.account.followers.or(@status.thread.account.followers.not_domain_blocked_by_account(@status.account)).where.not(domain: banned_domains + friend_domains)
    elsif @status.direct_visibility? || @status.limited_visibility?
      Account.none
    else
      @status.account.followers.where.not(domain: banned_domains + friend_domains)
    end
  end

  def inboxes_without_suspended_for(scope)
    scope.merge!(Account.without_suspended) unless unsafe?
    scope.inboxes
  end
end
