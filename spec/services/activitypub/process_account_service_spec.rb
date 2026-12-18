# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ActivityPub::ProcessAccountService do
  subject { described_class.new }

  def stub_webfinger!(software: '')
    webfinger = {
      subject: "acct:#{payload['preferredUsername']}@#{Addressable::URI.parse(payload['id']).host}",
      links: [
        {
          rel: 'self',
          href: payload['id'],
          type: 'application/activity+json',
        },
      ],
    }.deep_stringify_keys
    stub_request(:get, "#{Addressable::URI.parse(payload['id']).origin}/.well-known/webfinger?resource=#{webfinger['subject']}").to_return(body: webfinger.to_json, headers: { 'Content-Type': 'application/jrd+json' })
    stub_request(:get, 'https://example.com/.well-known/nodeinfo').to_return(body: "{\"software\":\"#{software}\"}", headers: { 'Content-Type': 'application/jrd+json' })
    stub_request(:get, 'https://foo.test/.well-known/nodeinfo').to_return(body: "{\"software\":\"#{software}\"}", headers: { 'Content-Type': 'application/jrd+json' })
  end

  describe 'about blocking new remote account' do
    subject { described_class.new.call(payload) }

    let(:hold_remote_new_accounts) { true }
    let(:permit_domain) { nil }
    let(:payload) do
      {
        id: 'https://foo.test',
        type: 'Actor',
        inbox: 'https://foo.test/inbox',
        preferredUsername: 'alice',
        actor_type: 'Person',
        summary: 'new bio',
      }.with_indifferent_access
    end

    before do
      stub_webfinger!
      Setting.hold_remote_new_accounts = hold_remote_new_accounts
      Fabricate(:specified_domain, domain: permit_domain, table: 0) if permit_domain
    end

    it 'creates pending account in a simple case' do
      expect(subject).to_not be_nil
      expect(subject.uri).to eq 'https://foo.test'
      expect(subject.suspended?).to be true
      expect(subject.remote_pending).to be true
    end

    context 'when is blocked' do
      let(:permit_domain) { 'foo.bar' }

      it 'creates pending account' do
        expect(subject).to_not be_nil
        expect(subject.suspended?).to be true
        expect(subject.remote_pending).to be true
      end

      context 'when the domain is not on list but hold_remote_new_accounts is disabled' do
        let(:hold_remote_new_accounts) { false }

        it 'creates normal account' do
          expect(subject).to_not be_nil
          expect(subject.suspended?).to be false
          expect(subject.remote_pending).to be false
        end
      end

      context 'with has existing account' do
        before do
          Fabricate(:account, uri: 'https://foo.test', domain: 'foo.test', username: 'alice', note: 'old bio')
        end

        it 'updated account' do
          expect(subject).to_not be_nil
          expect(subject.suspended?).to be false
          expect(subject.remote_pending).to be false
          expect(subject.note).to eq 'new bio'
        end
      end

      context 'with has existing suspended pending account' do
        before do
          Fabricate(:account, uri: 'https://foo.test', domain: 'foo.test', username: 'alice', note: 'old bio', suspended_at: 1.day.ago, remote_pending: true, suspension_origin: :local)
        end

        it 'updated account' do
          expect(subject).to_not be_nil
          expect(subject.suspended?).to be true
          expect(subject.remote_pending).to be true
          expect(subject.suspension_origin_local?).to be true
          expect(subject.note).to eq 'new bio'
        end
      end

      context 'with has existing suspended account' do
        before do
          Fabricate(:account, uri: 'https://foo.test', domain: 'foo.test', username: 'alice', note: 'old bio', suspended_at: 1.day.ago, suspension_origin: :local)
        end

        it 'does not update account' do
          expect(subject).to_not be_nil
          expect(subject.suspended?).to be true
          expect(subject.remote_pending).to be false
          expect(subject.suspension_origin_local?).to be true
          expect(subject.note).to eq 'old bio'
        end
      end
    end

    context 'when is in whitelist' do
      let(:permit_domain) { 'foo.test' }

      it 'does not create account' do
        expect(subject).to_not be_nil
        expect(subject.uri).to eq 'https://foo.test'
        expect(subject.suspended?).to be false
        expect(subject.remote_pending).to be false
      end
    end
  end

  context 'with searchability' do
    subject { described_class.new.call(payload) }

    let(:software) { 'mastodon' }
    let(:searchable_by) { 'https://www.w3.org/ns/activitystreams#Public' }
    let(:sender_bio) { '' }
    let(:indexable) { nil }
    let(:payload) do
      {
        id: 'https://foo.test',
        type: 'Actor',
        inbox: 'https://foo.test/inbox',
        preferredUsername: 'alice',
        followers: 'https://foo.test/followers',
        searchableBy: searchable_by,
        indexable: indexable,
        summary: sender_bio,
        actor_type: 'Person',
      }.with_indifferent_access
    end

    before do
      stub_webfinger!(software: software)
      Fabricate(:instance_info, domain: 'foo.test', software: software)
      stub_request(:get, 'https://foo.test/followers').to_return(body: '[]')
    end

    context 'when public' do
      it 'searchability is public' do
        expect(subject.searchability).to eq 'public'
      end
    end

    context 'when private' do
      let(:searchable_by) { 'https://foo.test/followers' }

      it 'searchability is private' do
        expect(subject.searchability).to eq 'private'
      end
    end

    context 'when direct' do
      let(:searchable_by) { 'https://foo.test' }

      it 'searchability is direct' do
        expect(subject.searchability).to eq 'direct'
      end
    end

    context 'when limited' do
      let(:searchable_by) { 'kmyblue:Limited' }

      it 'searchability is limited' do
        expect(subject.searchability).to eq 'limited'
      end
    end

    context 'when empty array' do
      let(:searchable_by) { '' }

      it 'searchability is direct' do
        expect(subject.searchability).to eq 'direct'
      end
    end

    context 'when unintended value' do
      let(:searchable_by) { 'ohagi' }

      it 'searchability is direct' do
        expect(subject.searchability).to eq 'limited'
      end
    end

    context 'when default value' do
      let(:searchable_by) { nil }

      it 'searchability is direct' do
        expect(subject.searchability).to eq 'direct'
      end
    end

    context 'when misskey user' do
      let(:software) { 'misskey' }
      let(:searchable_by) { nil }

      it 'searchability is public' do
        expect(subject.searchability).to eq 'public'
      end

      context 'with true indexable' do
        let(:indexable) { true }

        it 'searchability is public' do
          expect(subject.searchability).to eq 'public'
        end
      end

      context 'with false indexable' do
        let(:indexable) { false }

        it 'searchability is limited' do
          expect(subject.searchability).to eq 'limited'
        end
      end

      context 'with no-indexable key' do
        let(:payload) do
          {
            id: 'https://foo.test',
            type: 'Actor',
            inbox: 'https://foo.test/inbox',
            preferredUsername: 'alice',
            followers: 'https://foo.test/followers',
            searchableBy: searchable_by,
            summary: sender_bio,
          }.with_indifferent_access
        end

        it 'searchability is public' do
          expect(subject.searchability).to eq 'public'
        end
      end
    end

    context 'with bio' do
      let(:searchable_by) { nil }

      context 'with public' do
        let(:sender_bio) { '#searchable_by_all_users' }

        it 'searchability is public' do
          expect(subject.searchability).to eq 'public'
        end
      end

      context 'with private' do
        let(:sender_bio) { '#searchable_by_followers_only' }

        it 'searchability is private' do
          expect(subject.searchability).to eq 'private'
        end
      end

      context 'with direct' do
        let(:sender_bio) { '#searchable_by_reacted_users_only' }

        it 'searchability is direct' do
          expect(subject.searchability).to eq 'direct'
        end
      end

      context 'with limited' do
        let(:sender_bio) { '#searchable_by_nobody' }

        it 'searchability is limited' do
          expect(subject.searchability).to eq 'limited'
        end
      end
    end
  end

  context 'with subscription policy' do
    subject { described_class.new.call(payload) }

    let(:subscribable_by) { 'https://www.w3.org/ns/activitystreams#Public' }
    let(:sender_bio) { '' }
    let(:payload) do
      {
        id: 'https://foo.test',
        type: 'Actor',
        inbox: 'https://foo.test/inbox',
        preferredUsername: 'alice',
        followers: 'https://foo.test/followers',
        subscribableBy: subscribable_by,
        summary: sender_bio,
        actor_type: 'Person',
      }.with_indifferent_access
    end

    before do
      stub_webfinger!
      stub_request(:get, 'https://foo.test/followers').to_return(body: '[]')
    end

    context 'when public' do
      it 'subscription policy is allow' do
        expect(subject.subscription_policy.to_s).to eq 'allow'
      end
    end

    context 'when private' do
      let(:subscribable_by) { 'https://foo.test/followers' }

      it 'subscription policy is followers_only' do
        expect(subject.subscription_policy.to_s).to eq 'followers_only'
      end
    end

    context 'when empty' do
      let(:subscribable_by) { '' }

      it 'subscription policy is block' do
        expect(subject.subscription_policy.to_s).to eq 'block'
      end
    end

    context 'when default value' do
      let(:subscribable_by) { nil }

      it 'subscription policy is allow' do
        expect(subject.subscription_policy.to_s).to eq 'allow'
      end
    end

    context 'with bio' do
      let(:subscribable_by) { nil }

      context 'with no-subscribe' do
        let(:sender_bio) { '[subscribable:no]' }

        it 'subscription policy is block' do
          expect(subject.subscription_policy.to_s).to eq 'block'
        end
      end
    end
  end

  context 'with property values, an avatar, and a profile header' do
    let(:payload) do
      {
        id: 'https://foo.test',
        type: 'Actor',
        inbox: 'https://foo.test/inbox',
        preferredUsername: 'alice',
        attachment: [
          { type: 'PropertyValue', name: 'Pronouns', value: 'They/them' },
          { type: 'PropertyValue', name: 'Occupation', value: 'Unit test' },
          { type: 'PropertyValue', name: 'non-string', value: %w(foo bar) },
        ],
        image: {
          type: 'Image',
          mediaType: 'image/png',
          url: 'https://foo.test/image.png',
        },
        icon: {
          type: 'Image',
          url: [
            {
              mediaType: 'image/png',
              href: 'https://foo.test/icon.png',
            },
          ],
        },
      }.deep_stringify_keys
    end

    before do
      stub_webfinger!
      stub_request(:get, 'https://foo.test/image.png').to_return(request_fixture('avatar.txt'))
      stub_request(:get, 'https://foo.test/icon.png').to_return(request_fixture('avatar.txt'))
    end

    it 'parses property values, avatar and profile header as expected' do
      account = subject.call(payload)

      expect(account.fields)
        .to be_an(Array)
        .and have_attributes(size: 2)
      expect(account.fields.first)
        .to be_an(Account::Field)
        .and have_attributes(
          name: eq('Pronouns'),
          value: eq('They/them')
        )
      expect(account.fields.last)
        .to be_an(Account::Field)
        .and have_attributes(
          name: eq('Occupation'),
          value: eq('Unit test')
        )
      expect(account).to have_attributes(
        avatar_remote_url: 'https://foo.test/icon.png',
        header_remote_url: 'https://foo.test/image.png'
      )
    end
  end

  context 'with other settings' do
    let(:payload) do
      {
        id: 'https://foo.test',
        type: 'Actor',
        inbox: 'https://foo.test/inbox',
        preferredUsername: 'alice',
        otherSetting: [
          { type: 'PropertyValue', name: 'Pronouns', value: 'They/them' },
          { type: 'PropertyValue', name: 'Occupation', value: 'Unit test' },
        ],
      }.with_indifferent_access
    end

    before do
      stub_webfinger!
    end

    it 'parses out of attachment' do
      account = subject.call(payload)
      expect(account.settings).to be_a Hash
      expect(account.settings.size).to eq 2
      expect(account.settings['Pronouns']).to eq 'They/them'
      expect(account.settings['Occupation']).to eq 'Unit test'
    end
  end

  context 'when account is using note contains ng words' do
    subject do
      stub_webfinger!
      described_class.new.call(payload)
    end

    let!(:account) { Fabricate(:account, username: 'alice', domain: 'foo.test') }

    let(:payload) do
      {
        id: 'https://foo.test',
        type: 'Actor',
        inbox: 'https://foo.test/inbox',
        preferredUsername: 'alice',
        name: 'Ohagi',
      }.with_indifferent_access
    end

    it 'creates account when ng word is not set' do
      Fabricate(:ng_word, keyword: 'Amazon', stranger: false)
      subject
      expect(account.reload.display_name).to eq 'Ohagi'

      history = NgwordHistory.find_by(uri: payload[:id])
      expect(history).to be_nil
    end

    it 'does not create account when ng word is set' do
      Fabricate(:ng_word, keyword: 'Ohagi', stranger: false)
      subject
      expect(account.reload.display_name).to_not eq 'Ohagi'

      history = NgwordHistory.find_by(uri: payload[:id])
      expect(history).to_not be_nil
      expect(history.account_name_blocked?).to be true
      expect(history.within_ng_words?).to be true
      expect(history.keyword).to eq 'Ohagi'
    end
  end

  context 'with a single property value not wrapped in an array' do
    let(:payload) do
      {
        id: 'https://foo.test',
        type: 'Actor',
        inbox: 'https://foo.test/inbox',
        preferredUsername: 'alice',
        attachment: { type: 'PropertyValue', name: 'Pronouns', value: 'They/them' },
      }.deep_stringify_keys
    end

    before { stub_webfinger! }

    it 'parses the property value' do
      account = subject.call(payload)

      expect(account.fields)
        .to contain_exactly(have_attributes(name: 'Pronouns', value: 'They/them'))
    end

    context 'when the account was known with several fields' do
      let!(:alice) { Fabricate(:account, uri: 'https://foo.test', domain: 'foo.test', username: 'alice', fields: [{ 'name' => 'Pronouns', 'value' => 'They/them' }, { 'name' => 'Occupation', 'value' => 'Unit test' }]) }

      it 'keeps the remaining field' do
        subject.call(payload)

        expect(alice.reload.fields)
          .to contain_exactly(have_attributes(name: 'Pronouns', value: 'They/them'))
      end
    end
  end

  context 'with malformed attachments' do
    let(:payload) do
      {
        id: 'https://foo.test',
        type: 'Actor',
        inbox: 'https://foo.test/inbox',
        preferredUsername: 'alice',
        attachment: [
          'https://foo.test/attachment',
          42,
          { type: 'PropertyValue', name: 'Pronouns', value: 'They/them' },
        ],
      }.deep_stringify_keys
    end

    before { stub_webfinger! }

    it 'skips the malformed entries' do
      account = subject.call(payload)

      expect(account.fields)
        .to contain_exactly(have_attributes(name: 'Pronouns', value: 'They/them'))
    end
  end

  context 'with collection URIs' do
    let(:payload) do
      {
        'id' => 'https://foo.test',
        'type' => 'Actor',
        'preferredUsername' => 'alice',
        'inbox' => 'https://foo.test/inbox',
        'featured' => 'https://foo.test/featured',
        'followers' => 'https://foo.test/followers',
        'following' => 'https://foo.test/following',
        'featuredCollections' => 'https://foo.test/featured_collections',
      }
    end

    before do
      stub_webfinger!
      stub_request(:get, %r{^https://foo\.test/follow})
        .to_return(status: 200, body: '', headers: {})
    end

    it 'parses and sets the URIs, queues jobs to synchronize' do
      account = subject.call(payload)

      expect(account.featured_collection_url).to eq 'https://foo.test/featured'
      expect(account.followers_url).to eq 'https://foo.test/followers'
      expect(account.following_url).to eq 'https://foo.test/following'
      expect(account.collections_url).to eq 'https://foo.test/featured_collections'

      expect(ActivityPub::SynchronizeFeaturedCollectionWorker).to have_enqueued_sidekiq_job
      expect(ActivityPub::SynchronizeFeaturedCollectionsCollectionWorker).to have_enqueued_sidekiq_job
    end
  end

  context 'with a single keypair' do
    let(:public_key) { 'foo' }

    let(:payload) do
      {
        id: 'https://foo.test/actor',
        type: 'Actor',
        inbox: 'https://foo.test/inbox',
        preferredUsername: 'alice',
        publicKey: {
          id: 'https://foo.test/actor#key1',
          owner: 'https://foo.test/actor',
          publicKeyPem: public_key,
        },
      }.deep_stringify_keys
    end

    before { stub_webfinger! }

    it 'stores the key' do
      account = subject.call(payload)

      expect(account.public_key).to eq ''
      expect(account.keypairs).to contain_exactly(
        have_attributes(
          uri: 'https://foo.test/actor#key1',
          type: 'rsa',
          public_key:
        )
      )
    end

    context 'when the account was known with a legacy key' do
      let!(:alice) { Fabricate(:account, uri: 'https://foo.test/actor', domain: 'foo.test', username: 'alice', legacy_keypair: true) }

      it 'invalidates the legacy key and stores the new key' do
        expect { subject.call(payload) }
          .to change { alice.reload.public_key }.to('')
          .and change { alice.reload.keypairs.to_a }.from([]).to(contain_exactly(have_attributes({ uri: 'https://foo.test/actor#key1', type: 'rsa', public_key: })))
      end
    end

    context 'when the account was known with an old key' do
      let!(:alice) { Fabricate(:account, uri: 'https://foo.test/actor', domain: 'foo.test', username: 'alice') }

      before do
        alice.keypairs.delete_all
        Fabricate(:keypair, account: alice, uri: 'https://foo.test/actor#old-key', type: :rsa)
      end

      it 'invalidates the old key and stores the new key' do
        expect { subject.call(payload) }
          .to change { alice.reload.keypairs.to_a }.from(contain_exactly(have_attributes({ uri: 'https://foo.test/actor#old-key' }))).to(contain_exactly(have_attributes({ uri: 'https://foo.test/actor#key1', type: 'rsa', public_key: })))

        expect(alice.reload.public_key)
          .to eq ''
      end
    end
  end

  context 'when the key is in a separate document' do
    let(:key_id) { 'https://foo.test/actor/main-key' }
    let(:public_key) { 'foo' }

    let(:payload) do
      {
        id: 'https://foo.test/actor',
        type: 'Actor',
        inbox: 'https://foo.test/inbox',
        preferredUsername: 'alice',
        publicKey: key_id,
      }.deep_stringify_keys
    end

    let(:key_document) do
      {
        id: key_id,
        owner: 'https://foo.test/actor',
        publicKeyPem: public_key,
      }.deep_stringify_keys
    end

    before do
      stub_webfinger!
      stub_request(:get, key_id).to_return(status: 200, body: key_document.to_json, headers: { 'Content-Type': 'application/activity+json' })
    end

    it 'stores the key' do
      account = subject.call(payload)

      expect(account.public_key).to eq ''
      expect(account.keypairs).to contain_exactly(
        have_attributes(
          uri: key_id,
          public_key:,
          type: 'rsa'
        )
      )
    end

    context 'when the key document is a bogus copy of the author (GoToSocial quirk)' do
      let(:payload) do
        {
          id: 'https://foo.test/actor',
          type: 'Actor',
          inbox: 'https://foo.test/inbox',
          preferredUsername: 'alice',
          publicKey: {
            id: key_id,
            owner: 'https://foo.test/actor',
            publicKeyPem: public_key,
          },
        }.deep_stringify_keys
      end

      let(:key_document) { payload }

      it 'stores the key' do
        account = subject.call(payload)

        expect(account.public_key).to eq ''
        expect(account.keypairs).to contain_exactly(
          have_attributes(
            uri: key_id,
            public_key:,
            type: 'rsa'
          )
        )
      end
    end

    context 'when the account was known with a legacy key' do
      let!(:alice) { Fabricate(:account, uri: 'https://foo.test/actor', domain: 'foo.test', username: 'alice', legacy_keypair: true) }

      it 'invalidates the legacy key and stores the new key' do
        expect { subject.call(payload) }
          .to change { alice.reload.public_key }.to('')
          .and change { alice.reload.keypairs.to_a }.from([]).to(contain_exactly(have_attributes({ uri: key_id, type: 'rsa', public_key: })))
      end
    end

    context 'when the account was known with an old key' do
      let!(:alice) { Fabricate(:account, uri: 'https://foo.test/actor', domain: 'foo.test', username: 'alice') }

      before do
        alice.keypairs.delete_all
        Fabricate(:keypair, account: alice, uri: 'https://foo.test/actor#old-key', type: :rsa)
      end

      it 'invalidates the legacy key and stores the new key' do
        expect { subject.call(payload) }
          .to change { alice.reload.keypairs.to_a }.from(contain_exactly(have_attributes({ uri: 'https://foo.test/actor#old-key' }))).to(contain_exactly(have_attributes({ uri: key_id, type: 'rsa', public_key: })))

        expect(alice.reload.public_key)
          .to eq ''
      end
    end
  end

  context 'with multiple keypairs' do
    let(:payload) do
      {
        id: 'https://foo.test/actor',
        type: 'Actor',
        inbox: 'https://foo.test/inbox',
        preferredUsername: 'alice',
        publicKey: [
          {
            id: 'https://foo.test/actor#key1',
            owner: 'https://foo.test/actor',
            publicKeyPem: 'foo',
          },
          {
            id: 'https://foo.test/actor#key2',
            owner: 'https://foo.test/actor',
            publicKeyPem: 'bar',
          },
        ],
      }.deep_stringify_keys
    end

    before { stub_webfinger! }

    it 'stores the keys' do
      account = subject.call(payload)

      expect(account.public_key).to eq ''
      expect(account.keypairs).to contain_exactly(
        have_attributes(
          uri: 'https://foo.test/actor#key1',
          type: 'rsa',
          public_key: 'foo'
        ),
        have_attributes(
          uri: 'https://foo.test/actor#key2',
          type: 'rsa',
          public_key: 'bar'
        )
      )
    end

    context 'when the account was known with a legacy key' do
      let!(:alice) { Fabricate(:account, uri: 'https://foo.test/actor', domain: 'foo.test', username: 'alice', legacy_keypair: true) }

      it 'invalidates the legacy key and stores the new keys' do
        expect { subject.call(payload) }
          .to change { alice.reload.public_key }.to('')
          .and change { alice.keypairs.to_a }.from([]).to(
            contain_exactly(
              have_attributes({ uri: 'https://foo.test/actor#key1', type: 'rsa', public_key: 'foo' }),
              have_attributes({ uri: 'https://foo.test/actor#key2', type: 'rsa', public_key: 'bar' })
            )
          )
      end
    end
  end

  context 'with multiple keypairs using FEP-521a' do
    let(:payload) do
      {
        id: 'https://foo.test/actor',
        type: 'Actor',
        inbox: 'https://foo.test/inbox',
        preferredUsername: 'alice',
        assertionMethod: [
          {
            id: 'https://foo.test/actor#key1',
            type: 'Multikey',
            controller: 'https://foo.test/actor',
            publicKeyMultibase: 'z4MXj1wBzi9jUstyPMS4jQqB6KdJaiatPkAtVtGc6bQEQEEsKTic4G7Rou3iBf9vPmT5dbkm9qsZsuVNjq8HCuW1w24nhBFGkRE4cd2Uf2tfrB3N7h4mnyPp1BF3ZttHTYv3DLUPi1zMdkULiow3M1GfXkoC6DoxDUm1jmN6GBj22SjVsr6dxezRVQc7aj9TxE7JLbMH1wh5X3kA58H3DFW8rnYMakFGbca5CB2Jf6CnGQZmL7o5uJAdTwXfy2iiiyPxXEGerMhHwhjTA1mKYobyk2CpeEcmvynADfNZ5MBvcCS7m3XkFCMNUYBS9NQ3fze6vMSUPsNa6GVYmKx2x6JrdEjCk3qRMMmyjnjCMfR4pXbRMZa3i', # rubocop:disable Layout/LineLength
          },
          {
            id: 'https://foo.test/actor#key2',
            type: 'Multikey',
            controller: 'https://foo.test/actor',
            publicKeyMultibase: 'z2MGw4gk84USotaWf4AkJ83DcnrfgGaceF86KQXRYMfQ7xqnUG81FVWa2N5inzNigXsDkm2LxpuyYSajqZr1CwHqnJbVEw1rhN25tbJSFyej6TejRh3k67CK9nTVHdXFoVKgAFxLwgiqJwCyyYWesaQKXAQfwXYqCBxPyaDjFfWkya6xeLaNuKFYGLcVzZZQjL99dnzUpNiENFPkVmJokE1wKPpHttGpLgm9sizHNDFuwHaz2ZZRnnZ6CT95FzdrMmaDXofn1ikbKBTdumuiRWSVwwZXffcXRN6Ti1a8NfhxQDdqhT7CAmM9NjQhnrqs1vss6YdcrHP5GmQN2Mz8GenQZFnyhJZK2iPxETnxq7YJRqTduN8KC8SMfjLVB8LD7rBM5d6s8dopdgJCVBpy2p', # rubocop:disable Layout/LineLength
            expires: '2225-12-01T00:00:00Z',
          },
        ],
      }.deep_stringify_keys
    end

    before { stub_webfinger! }

    it 'stores the keys' do
      account = subject.call(payload)

      expect(account.public_key).to eq ''
      expect(account.keypairs).to contain_exactly(
        have_attributes(
          uri: 'https://foo.test/actor#key1',
          type: 'rsa'
        ),
        have_attributes(
          uri: 'https://foo.test/actor#key2',
          type: 'rsa',
          expires_at: '2225-12-01T00:00:00Z'.to_datetime.utc
        )
      )
    end

    context 'when the account was known with a legacy key' do
      let!(:alice) { Fabricate(:account, uri: 'https://foo.test/actor', domain: 'foo.test', username: 'alice', legacy_keypair: true) }

      it 'invalidates the legacy key and stores the new keys' do
        expect { subject.call(payload) }
          .to change { alice.reload.public_key }.to('')
          .and change { alice.keypairs.to_a }.from([]).to(
            contain_exactly(
              have_attributes({ uri: 'https://foo.test/actor#key1', type: 'rsa' }),
              have_attributes({ uri: 'https://foo.test/actor#key2', type: 'rsa' })
            )
          )
      end
    end

    context 'with multiple keypairs using both the old format and FEP-521a' do
      let(:payload) do
        {
          id: 'https://foo.test/actor',
          type: 'Actor',
          inbox: 'https://foo.test/inbox',
          preferredUsername: 'alice',
          publicKey: {
            id: 'https://foo.test/actor#key1',
            owner: 'https://foo.test/actor',
            publicKeyPem: 'foo',
          },
          assertionMethod: [
            {
              id: 'https://foo.test/actor#key2',
              type: 'Multikey',
              controller: 'https://foo.test/actor',
              publicKeyMultibase: 'z2MGw4gk84USotaWf4AkJ83DcnrfgGaceF86KQXRYMfQ7xqnUG81FVWa2N5inzNigXsDkm2LxpuyYSajqZr1CwHqnJbVEw1rhN25tbJSFyej6TejRh3k67CK9nTVHdXFoVKgAFxLwgiqJwCyyYWesaQKXAQfwXYqCBxPyaDjFfWkya6xeLaNuKFYGLcVzZZQjL99dnzUpNiENFPkVmJokE1wKPpHttGpLgm9sizHNDFuwHaz2ZZRnnZ6CT95FzdrMmaDXofn1ikbKBTdumuiRWSVwwZXffcXRN6Ti1a8NfhxQDdqhT7CAmM9NjQhnrqs1vss6YdcrHP5GmQN2Mz8GenQZFnyhJZK2iPxETnxq7YJRqTduN8KC8SMfjLVB8LD7rBM5d6s8dopdgJCVBpy2p', # rubocop:disable Layout/LineLength
              expires: '2225-12-01T00:00:00Z',
            },
          ],
        }.deep_stringify_keys
      end

      before { stub_webfinger! }

      it 'stores the keys' do
        account = subject.call(payload)

        expect(account.public_key).to eq ''
        expect(account.keypairs).to contain_exactly(
          have_attributes(
            uri: 'https://foo.test/actor#key1',
            type: 'rsa'
          ),
          have_attributes(
            uri: 'https://foo.test/actor#key2',
            type: 'rsa',
            expires_at: '2225-12-01T00:00:00Z'.to_datetime.utc
          )
        )
      end

      context 'when the account was known with a legacy key' do
        let!(:alice) { Fabricate(:account, uri: 'https://foo.test/actor', domain: 'foo.test', username: 'alice', legacy_keypair: true) }

        it 'invalidates the legacy key and stores the new keys' do
          expect { subject.call(payload) }
            .to change { alice.reload.public_key }.to('')
            .and change { alice.keypairs.to_a }.from([]).to(
              contain_exactly(
                have_attributes({ uri: 'https://foo.test/actor#key1', type: 'rsa' }),
                have_attributes({ uri: 'https://foo.test/actor#key2', type: 'rsa' })
              )
            )
        end
      end
    end
  end

  context 'with an account that has changed URI but not handle (typically, losing Mastodon database)' do
    let!(:account) { Fabricate(:remote_account, username: 'alice', domain: 'example.com', uri: 'https://example.com/users/alice') }

    let(:payload) do
      {
        id: 'https://example.com/ap/users/1234',
        type: 'Actor',
        inbox: 'https://example.com/ap/users/1234/inbox',
        webfinger: 'alice@example.com',
        preferredUsername: 'alice',
        attachment: [
          { type: 'PropertyValue', name: 'Pronouns', value: 'They/them' },
          { type: 'PropertyValue', name: 'Occupation', value: 'Unit test' },
        ],
      }.deep_stringify_keys
    end

    before do
      stub_webfinger!
    end

    it 'properly updates the existing account, without creating a new one or calling AccountMergingWorker' do
      expect { subject.call(payload) }
        .to change { account.reload.uri }.from('https://example.com/users/alice').to('https://example.com/ap/users/1234')
        .and not_change { account.reload.acct }
        .and(not_change { Account.count })

      expect(AccountMergingWorker)
        .to_not have_enqueued_sidekiq_job(AccountMergingWorker)

      expect(account.fields)
        .to be_an(Array)
        .and have_attributes(size: 2)
      expect(account.fields.first)
        .to be_an(Account::Field)
        .and have_attributes(
          name: eq('Pronouns'),
          value: eq('They/them')
        )
      expect(account.fields.last)
        .to be_an(Account::Field)
        .and have_attributes(
          name: eq('Occupation'),
          value: eq('Unit test')
        )
    end
  end

  context 'with an account that has changed names through `webfinger` property' do
    let!(:account) { Fabricate(:remote_account, username: 'bob', domain: 'foo.test', uri: 'https://foo.test', inbox_url: 'https://foo.test/inbox') }

    let(:payload) do
      {
        id: 'https://foo.test',
        type: 'Actor',
        inbox: 'https://foo.test/inbox',
        webfinger: 'alice@example.com',
        attachment: [
          { type: 'PropertyValue', name: 'Pronouns', value: 'They/them' },
          { type: 'PropertyValue', name: 'Occupation', value: 'Unit test' },
        ],
      }.deep_stringify_keys
    end

    before do
      stub_webfinger!
      webfinger = {
        subject: 'acct:alice@example.com',
        links: [
          {
            rel: 'self',
            href: 'https://foo.test',
            type: 'application/activity+json',
          },
        ],
      }.deep_stringify_keys
      stub_request(:get, 'https://example.com/.well-known/webfinger?resource=acct:alice@example.com').to_return(body: webfinger.to_json, headers: { 'Content-Type': 'application/jrd+json' })
    end

    it 'parses property values, avatar and profile header as expected, updates account username without creating a new one or calling AccountMergingWorker' do
      expect { subject.call(payload) }
        .to change { account.reload.username }.from('bob').to('alice')
        .and change { account.reload.domain }.from('foo.test').to('example.com')
        .and not_change { account.reload.uri }
        .and(not_change { Account.count })

      expect(AccountMergingWorker)
        .to_not have_enqueued_sidekiq_job(AccountMergingWorker)

      expect(account.fields)
        .to be_an(Array)
        .and have_attributes(size: 2)
      expect(account.fields.first)
        .to be_an(Account::Field)
        .and have_attributes(
          name: eq('Pronouns'),
          value: eq('They/them')
        )
      expect(account.fields.last)
        .to be_an(Account::Field)
        .and have_attributes(
          name: eq('Occupation'),
          value: eq('Unit test')
        )
    end

    context 'when the destination handle is already occupied' do
      let!(:conflicting_account) { Fabricate(:remote_account, username: 'alice', domain: 'example.com', uri: 'https://foo.test/original_alice', inbox_url: 'https://foo.test/original_alice/inbox') }

      it 'updates the profile without creating a new one or calling AccountMergingWorker, renames conflicting and schedules refresh' do
        expect { subject.call(payload) }
          .to change { account.reload.username }.from('bob').to('alice')
          .and change { account.reload.domain }.from('foo.test').to('example.com')
          .and not_change { account.reload.uri }
          .and change { conflicting_account.reload.username }.from('alice').to("! #{conflicting_account.id}")
          .and(not_change { Account.count })

        expect(AccountRefreshWorker)
          .to have_enqueued_sidekiq_job(conflicting_account.id, { 'request_id' => /.*-.*@.*/ })

        expect(AccountMergingWorker)
          .to_not have_enqueued_sidekiq_job

        expect(account.fields)
          .to be_an(Array)
          .and have_attributes(size: 2)
        expect(account.fields.first)
          .to be_an(Account::Field)
          .and have_attributes(
            name: eq('Pronouns'),
            value: eq('They/them')
          )
        expect(account.fields.last)
          .to be_an(Account::Field)
          .and have_attributes(
            name: eq('Occupation'),
            value: eq('Unit test')
          )
      end
    end
  end

  context 'with an account that has changed names and domain through `preferredUsername` property' do
    let!(:account) { Fabricate(:remote_account, username: 'bob', domain: 'foo.test', uri: 'https://foo.test', inbox_url: 'https://foo.test/inbox') }

    let(:payload) do
      {
        id: 'https://foo.test',
        type: 'Actor',
        inbox: 'https://foo.test/inbox',
        preferredUsername: 'alice',
        attachment: [
          { type: 'PropertyValue', name: 'Pronouns', value: 'They/them' },
          { type: 'PropertyValue', name: 'Occupation', value: 'Unit test' },
        ],
      }.deep_stringify_keys
    end

    before do
      stub_webfinger!
    end

    it 'parses property values, avatar and profile header as expected, updates account username without creating a new one or calling AccountMergingWorker' do
      expect { subject.call(payload) }
        .to change { account.reload.username }.from('bob').to('alice')
        .and not_change { account.reload.uri }
        .and(not_change { Account.count })

      expect(AccountMergingWorker)
        .to_not have_enqueued_sidekiq_job

      expect(account.fields)
        .to be_an(Array)
        .and have_attributes(size: 2)
      expect(account.fields.first)
        .to be_an(Account::Field)
        .and have_attributes(
          name: eq('Pronouns'),
          value: eq('They/them')
        )
      expect(account.fields.last)
        .to be_an(Account::Field)
        .and have_attributes(
          name: eq('Occupation'),
          value: eq('Unit test')
        )
    end

    context 'when the destination handle is already occupied' do
      let!(:conflicting_account) { Fabricate(:remote_account, username: 'alice', domain: 'foo.test', uri: 'https://foo.test/original_alice', inbox_url: 'https://foo.test/original_alice/inbox') }

      it 'updates the profile without creating a new one or calling AccountMergingWorker, renames conflicting and schedules refresh' do
        expect { subject.call(payload) }
          .to change { account.reload.username }.from('bob').to('alice')
          .and not_change { account.reload.domain }
          .and not_change { account.reload.uri }
          .and change { conflicting_account.reload.username }.from('alice').to("! #{conflicting_account.id}")
          .and(not_change { Account.count })

        expect(AccountRefreshWorker)
          .to have_enqueued_sidekiq_job(conflicting_account.id, { 'request_id' => /.*-.*@.*/ })

        expect(AccountMergingWorker)
          .to_not have_enqueued_sidekiq_job

        expect(account.fields)
          .to be_an(Array)
          .and have_attributes(size: 2)
        expect(account.fields.first)
          .to be_an(Account::Field)
          .and have_attributes(
            name: eq('Pronouns'),
            value: eq('They/them')
          )
        expect(account.fields.last)
          .to be_an(Account::Field)
          .and have_attributes(
            name: eq('Occupation'),
            value: eq('Unit test')
          )
      end
    end
  end

  context 'with attribution domains' do
    let(:payload) do
      {
        id: 'https://foo.test',
        type: 'Actor',
        inbox: 'https://foo.test/inbox',
        preferredUsername: 'alice',
        attributionDomains: [
          'example.com',
        ],
      }.deep_stringify_keys
    end

    before { stub_webfinger! }

    it 'parses attribution domains' do
      account = subject.call(payload)

      expect(account.attribution_domains)
        .to match_array(%w(example.com))
    end
  end

  context 'with profile settings' do
    let(:payload) do
      {
        id: 'https://foo.test',
        type: 'Actor',
        inbox: 'https://foo.test/inbox',
        preferredUsername: 'alice',
        showMedia: true,
        showRepliesInMedia: false,
        showFeatured: false,
      }.deep_stringify_keys
    end

    before { stub_webfinger! }

    it 'sets the profile settings as expected' do
      account = subject.call(payload)

      expect(account)
        .to have_attributes(
          show_media: true,
          show_media_replies: false,
          show_featured: false
        )
    end
  end

  context 'with inlined feature collection' do
    let(:payload) do
      {
        id: 'https://foo.test',
        type: 'Actor',
        inbox: 'https://foo.test/inbox',
        preferredUsername: 'alice',
        featured: {
          type: 'OrderedCollection',
          orderedItems: ['https://example.com/statuses/1'],
        },
      }.deep_stringify_keys
    end

    before { stub_webfinger! }

    it 'queues featured collection synchronization', :aggregate_failures do
      account = subject.call(payload)

      expect(account.featured_collection_url).to eq ''
      expect(ActivityPub::SynchronizeFeaturedCollectionWorker).to have_enqueued_sidekiq_job(account.id, { 'hashtag' => true, 'request_id' => anything, 'collection' => payload['featured'] })
    end
  end

  context 'when account is not suspended' do
    subject { described_class.new.call(payload) }

    let(:payload) do
      {
        id: 'https://example.com',
        preferredUsername: 'alice',
        type: 'Actor',
        inbox: 'https://example.com/inbox',
        suspended: true,
      }.deep_stringify_keys
    end

    before do
      stub_webfinger!

      Fabricate(:account, username: 'alice', domain: 'example.com')

      allow(Admin::SuspensionWorker).to receive(:perform_async)
    end

    it 'suspends account remotely' do
      expect(subject.suspended?).to be true
      expect(subject.suspension_origin_remote?).to be true
    end

    it 'queues suspension worker' do
      subject
      expect(Admin::SuspensionWorker).to have_received(:perform_async)
    end
  end

  context 'when account is suspended' do
    subject { described_class.new.call(payload) }

    let!(:account) { Fabricate(:account, username: 'alice', domain: 'example.com', display_name: '') }

    let(:payload) do
      {
        id: 'https://example.com',
        preferredUsername: 'alice',
        type: 'Actor',
        inbox: 'https://example.com/inbox',
        suspended: false,
        name: 'Hoge',
      }.deep_stringify_keys
    end

    before do
      stub_webfinger!

      allow(Admin::UnsuspensionWorker).to receive(:perform_async)

      account.suspend!(origin: suspension_origin)
    end

    context 'when locally' do
      let(:suspension_origin) { :local }

      it 'does not unsuspend it' do
        expect(subject.suspended?).to be true
      end

      it 'does not update any attributes' do
        expect(subject.display_name).to_not eq 'Hoge'
      end
    end

    context 'when remotely' do
      let(:suspension_origin) { :remote }

      it 'unsuspends it' do
        expect(subject.suspended?).to be false
      end

      it 'queues unsuspension worker' do
        subject
        expect(Admin::UnsuspensionWorker).to have_received(:perform_async)
      end

      it 'updates attributes' do
        expect(subject.display_name).to eq 'Hoge'
      end
    end
  end

  context 'when discovering many subdomains in a short timeframe' do
    subject do
      8.times do |i|
        domain = "test#{i}.testdomain.com"
        json = {
          id: "https://#{domain}/users/1",
          preferredUsername: 'alice',
          type: 'Actor',
          inbox: "https://#{domain}/inbox",
        }.deep_stringify_keys
        described_class.new.call(json)
      end
    end

    before do
      stub_const 'ActivityPub::ProcessAccountService::SUBDOMAINS_RATELIMIT', 5

      8.times do |i|
        domain = "test#{i}.testdomain.com"

        webfinger = {
          subject: "acct:alice@#{domain}",
          links: [{ rel: 'self', href: "https://#{domain}/users/1", type: 'application/activity+json' }],
        }.deep_stringify_keys

        stub_request(:get, "https://#{domain}/.well-known/webfinger?resource=acct:alice@#{domain}").to_return(body: webfinger.to_json, headers: { 'Content-Type': 'application/jrd+json' })
        stub_request(:get, "https://#{domain}/.well-known/nodeinfo").to_return(body: '{}')
      end
    end

    it 'creates accounts without exceeding rate limit' do
      expect { subject }
        .to create_some_remote_accounts
        .and create_fewer_than_rate_limit_accounts
    end
  end

  context 'when Accounts referencing other accounts' do
    let(:payload) do
      {
        '@context': ['https://www.w3.org/ns/activitystreams'],
        id: 'https://foo.test/users/1',
        type: 'Person',
        inbox: 'https://foo.test/inbox',
        featured: 'https://foo.test/users/1/featured',
        preferredUsername: 'user1',
      }.deep_stringify_keys
    end

    before do
      stub_const 'ActivityPub::ProcessAccountService::DISCOVERIES_PER_REQUEST', 5

      8.times do |i|
        actor_json = {
          '@context': ['https://www.w3.org/ns/activitystreams'],
          id: "https://foo.test/users/#{i}",
          type: 'Person',
          inbox: 'https://foo.test/inbox',
          featured: "https://foo.test/users/#{i}/featured",
          preferredUsername: "user#{i}",
        }.deep_stringify_keys
        status_json = {
          '@context': ['https://www.w3.org/ns/activitystreams'],
          id: "https://foo.test/users/#{i}/status",
          attributedTo: "https://foo.test/users/#{i}",
          type: 'Note',
          content: "@user#{i + 1} test",
          tag: [
            {
              type: 'Mention',
              href: "https://foo.test/users/#{i + 1}",
              name: "@user#{i + 1}",
            },
          ],
          to: ['as:Public', "https://foo.test/users/#{i + 1}"],
        }.deep_stringify_keys
        featured_json = {
          '@context': ['https://www.w3.org/ns/activitystreams'],
          id: "https://foo.test/users/#{i}/featured",
          type: 'OrderedCollection',
          totalItems: 1,
          orderedItems: [status_json],
        }.deep_stringify_keys
        webfinger = {
          subject: "acct:user#{i}@foo.test",
          links: [{ rel: 'self', href: "https://foo.test/users/#{i}", type: 'application/activity+json' }],
        }.deep_stringify_keys
        stub_request(:get, "https://foo.test/users/#{i}").to_return(status: 200, body: actor_json.to_json, headers: { 'Content-Type': 'application/activity+json' })
        stub_request(:get, "https://foo.test/users/#{i}/featured").to_return(status: 200, body: featured_json.to_json, headers: { 'Content-Type': 'application/activity+json' })
        stub_request(:get, "https://foo.test/users/#{i}/status").to_return(status: 200, body: status_json.to_json, headers: { 'Content-Type': 'application/activity+json' })
        stub_request(:get, "https://foo.test/.well-known/webfinger?resource=acct:user#{i}@foo.test").to_return(body: webfinger.to_json, headers: { 'Content-Type': 'application/jrd+json' })
        stub_request(:get, 'https://foo.test/.well-known/nodeinfo').to_return(body: '{}')
      end
    end

    it 'creates accounts without exceeding rate limit', :inline_jobs do
      expect { subject.call(payload) }
        .to create_some_remote_accounts
        .and create_fewer_than_rate_limit_accounts
    end
  end

  context 'with interaction policy' do
    let(:payload) do
      {
        id: 'https://foo.test',
        preferredUsername: 'alice',
        type: 'Actor',
        inbox: 'https://foo.test/inbox',
        followers: 'https://foo.test/followers',
        following: 'https://foo.test/following',
        interactionPolicy: {
          canFeature: {
            automaticApproval: 'https://foo.test',
            manualApproval: [
              'https://foo.test/followers',
              'https://foo.test/following',
            ],
          },
        },
      }.deep_stringify_keys
    end

    before do
      stub_webfinger!

      stub_request(:get, %r{^https://foo\.test/follow})
        .to_return(status: 200, body: '', headers: {})
    end

    context 'when collections feature is enabled' do
      it 'sets the interaction policy to the correct value' do
        account = subject.call(payload)

        expect(account.feature_approval_policy).to eq 0b100000000000000001100
      end
    end
  end

  private

  def create_some_remote_accounts
    change(Account.remote, :count).by_at_least(2)
  end

  def create_fewer_than_rate_limit_accounts
    change(Account.remote, :count).by_at_most(5)
  end
end
