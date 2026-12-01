# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Auth Registrations' do
  shared_examples 'registration mode based responses' do
    context 'when in single user mode and open for registration' do
      before do
        Setting.registrations_mode = 'open'
        allow(Rails.configuration.x).to receive(:single_user_mode).and_return(true)
      end

      it 'redirects to sign-in' do
        Fabricate(:account)
        subject

        expect(response).to redirect_to(new_user_session_path)
        expect(Rails.configuration.x).to have_received(:single_user_mode)
      end
    end

    context 'when registrations closed and not in single user mode' do
      before do
        Setting.registrations_mode = 'none'
        allow(Rails.configuration.x).to receive(:single_user_mode).and_return(false)
      end

      it 'redirects to sign-in' do
        subject

        expect(response).to redirect_to(new_user_session_path)
        expect(Rails.configuration.x).to have_received(:single_user_mode)
      end
    end
  end

  describe 'GET /auth/sign_up' do
    subject { get new_user_registration_path }

    it_behaves_like 'registration mode based responses'
  end

  describe 'PUT #update' do
    let(:current_password) { 'current password' }
    let(:user) { Fabricate(:user, password: current_password) }

    before { sign_in(user) }

    it 'requires the current password to update the email' do
      expect do
        put user_registration_path, params: {
          user: {
            email: 'newemail@example.com',
            current_password: 'something',
          },
        }
      end.to_not(change { user.reload.unconfirmed_email })

      expect(response).to have_http_status(422)
      expect(response.headers['Cache-Control'])
        .to include('private, no-store')
    end

    it 'requires the password confirmation' do
      expect do
        put user_registration_path, params: {
          user: {
            password: 'new password',
            password_confirmation: 'something else',
            current_password: current_password,
          },
        }
      end.to_not(change { user.reload.encrypted_password })

      expect(response).to have_http_status(422)
    end

    it 'requires the current password to update the password' do
      expect do
        put user_registration_path, params: {
          user: {
            password: 'new password',
            password_confirmation: 'new password',
            current_password: 'something',
          },
        }
      end.to_not(change { user.reload.encrypted_password })

      expect(response).to have_http_status(422)
    end

    context 'when suspended' do
      let(:user) { Fabricate(:user, account_attributes: { username: 'test', suspended_at: Time.now.utc }) }

      it 'returns http forbidden' do
        put user_registration_path

        expect(response).to have_http_status(403)
      end
    end

    context 'when deleted' do
      let(:user) { Fabricate(:user, account_attributes: { username: 'test', requested_deletion_at: Time.now.utc }) }

      it 'returns http forbidden' do
        put user_registration_path

        expect(response).to have_http_status(403)
      end
    end
  end

  describe 'POST #create' do
    subject { post user_registration_path }

    let(:accept_language) { 'de' }

    around do |example|
      I18n.with_locale(I18n.locale) do
        example.run
      end
    end

    it_behaves_like 'registration mode based responses'

    context 'when user has not agreed to terms of service' do
      subject do
        post user_registration_path,
             params: { user: { account_attributes: { username: 'test' }, email: 'test@example.com', password: '12345678', password_confirmation: '12345678', agreement: 'false' } },
             headers: { 'Accept-Language' => accept_language }
      end

      before { Setting.registrations_mode = 'open' }

      it 'does not create user' do
        subject

        user = User.find_by(email: 'test@example.com')
        expect(user).to be_nil
      end
    end

    context 'when user has an email address requiring approval' do
      subject do
        post user_registration_path,
             params: { user: { account_attributes: { username: 'test' }, email: 'test@example.com', password: '12345678', password_confirmation: '12345678', agreement: 'true' } },
             headers: { 'Accept-Language' => accept_language }
      end

      before do
        Setting.registrations_mode = 'open'
        Fabricate(:email_domain_block, allow_with_approval: true, domain: 'example.com')
      end

      it 'creates unapproved user and redirects to setup' do
        subject
        expect(response).to redirect_to auth_setup_path

        user = User.find_by(email: 'test@example.com')
        expect(user).to_not be_nil
        expect(user.locale).to eq(accept_language)
        expect(user.approved).to be(false)
      end
    end

    context 'when user has an email address requiring approval through a MX record' do
      subject do
        post user_registration_path,
             params: { user: { account_attributes: { username: 'test' }, email: 'test@example.com', password: '12345678', password_confirmation: '12345678', agreement: 'true' } },
             headers: { 'Accept-Language' => accept_language }
      end

      before do
        Setting.registrations_mode = 'open'
        Fabricate(:email_domain_block, allow_with_approval: true, domain: 'mail.example.com')
        allow(User).to receive(:skip_mx_check?).and_return(false)
        configure_mx(domain: 'example.com', exchange: 'mail.example.com')
      end

      it 'creates unapproved user and redirects to setup' do
        subject

        expect(response).to redirect_to auth_setup_path

        user = User.find_by(email: 'test@example.com')
        expect(user).to_not be_nil
        expect(user.locale).to eq(accept_language)
        expect(user.approved).to be(false)
      end
    end

    context 'with an already taken username' do
      subject do
        post user_registration_path,
             params: { user: { account_attributes: { username: 'test' }, email: 'test@example.com', password: '12345678', password_confirmation: '12345678', agreement: 'true' } }
      end

      before do
        Fabricate(:account, username: 'test')
        Setting.registrations_mode = 'open'
      end

      it 'responds with an error message about the username' do
        subject

        expect(response).to have_http_status(422)
        expect(username_error_text).to eq(I18n.t('errors.messages.taken'))
      end

      def username_error_text
        response.parsed_body.css('.user_account_username .error').text
      end
    end

    context 'when max user count is set' do
      subject do
        post user_registration_path,
             params: { user: { account_attributes: { username: 'test' }, email: 'test@example.com', password: '12345678', password_confirmation: '12345678', agreement: 'true' } },
             headers: { 'Accept-Language' => accept_language }
      end

      let(:users_max) { 3 }

      before do
        Fabricate(:user)
        Fabricate(:user)
        Setting.registrations_mode = 'open'
        Setting.registrations_limit = users_max
      end

      it 'redirects to setup' do
        subject
        expect(response).to redirect_to auth_setup_path
      end

      it 'creates user' do
        subject
        user = User.find_by(email: 'test@example.com')
        expect(user).to_not be_nil
        expect(user.locale).to eq(accept_language)
      end

      context 'when limit is reached' do
        let(:users_max) { 2 }

        it 'does not create user' do
          subject
          user = User.find_by(email: 'test@example.com')
          expect(user).to be_nil
        end

        context 'with invite' do
          subject do
            post user_registration_path,
                 params: { user: { account_attributes: { username: 'test' }, email: 'test@example.com', password: '12345678', password_confirmation: '12345678', agreement: 'true' } },
                 headers: { 'Accept-Language' => accept_language }
          end

          let(:invite) { Fabricate(:invite) }

          it 'creates user' do
            subject
            user = User.find_by(email: 'test@example.com')
            expect(user).to_not be_nil
            expect(user.locale).to eq(accept_language)
          end
        end
      end
    end

    context 'when max user count per day is set' do
      subject do
        post user_registration_path,
             params: { user: { account_attributes: { username: 'test' }, email: 'test@example.com', password: '12345678', password_confirmation: '12345678', agreement: 'true' } },
             headers: { 'Accept-Language' => accept_language }
      end

      let(:users_max) { 2 }
      let(:created_at) { Time.now.utc }
      let(:precreate_users) { true }

      before do
        Fabricate(:user, created_at: created_at) if precreate_users
        Setting.registrations_mode = 'open'
        Setting.registrations_limit_per_day = users_max
      end

      it 'creates user' do
        subject
        user = User.find_by(email: 'test@example.com')
        expect(user).to_not be_nil
        expect(user.locale).to eq(accept_language)
      end

      context 'when limit is reached' do
        let(:users_max) { 2 }
        let(:created_at) { Time.now.utc - 1.day }
        let(:precreate_users) { false }

        before do
          travel_to Time.now.utc - 1.day
          Fabricate(:user)
          create_other_user
        end

        it 'does not create user yesterday' do
          subject
          user = User.find_by(email: 'test@example.com')
          expect(user).to be_nil
        end

        it 'creates user' do
          travel_to Time.now.utc + 1.day
          subject
          user = User.find_by(email: 'test@example.com')
          expect(user).to_not be_nil
          expect(user.locale).to eq(accept_language)
        end
      end

      def create_other_user
        post user_registration_path,
             params: { user: { account_attributes: { username: 'test' }, email: 'test@example.com', password: '12345678', password_confirmation: '12345678', agreement: 'true' } },
             headers: { 'Accept-Language' => accept_language }
      end
    end

    context 'when registration rejection username pattern is set' do
      subject do
        post user_registration_path,
             params: { user: { account_attributes: { username: 'test' }, email: 'test@example.com', password: '12345678', password_confirmation: '12345678', agreement: 'true' } },
             headers: { 'Accept-Language' => accept_language }
      end

      it 'creates user without patterns set' do
        subject
        expect(new_user).to_not be_nil
        expect(new_user.approved?).to be true
      end

      it 'creates user without pattern matches' do
        Setting.registration_reject_username_pattern = 'latest'
        subject
        expect(new_user).to_not be_nil
        expect(new_user.approved?).to be true
      end

      it 'creates user without exp pattern matches' do
        Setting.registration_reject_username_pattern = '?^est'
        subject
        expect(new_user).to_not be_nil
        expect(new_user.approved?).to be true
      end

      it 'does not create user with pattern matches' do
        Setting.registration_reject_username_pattern = 'test'
        subject
        expect(new_user).to be_nil
      end

      it 'does not create user with exp pattern matches' do
        Setting.registration_reject_username_pattern = '?te.+t'
        subject
        expect(new_user).to be_nil
      end

      def new_user
        User.find_by(email: 'test@example.com')
      end
    end

    context 'when registration rejection email pattern is set' do
      subject do
        post user_registration_path,
             params: { user: { account_attributes: { username: 'test' }, email: 'test@example.com', password: '12345678', password_confirmation: '12345678', agreement: 'true' } },
             headers: { 'Accept-Language' => accept_language }
      end

      it 'creates user without pattern matches' do
        Setting.registration_reject_email_pattern = 'latest'
        subject
        expect(new_user).to_not be_nil
        expect(new_user.approved?).to be true
      end

      it 'creates user without exp pattern matches' do
        Setting.registration_reject_email_pattern = '?@ple'
        subject
        expect(new_user).to_not be_nil
        expect(new_user.approved?).to be true
      end

      it 'does not create user with pattern matches' do
        Setting.registration_reject_email_pattern = 'example.com'
        subject
        expect(new_user).to be_nil
      end

      it 'does not create user with exp pattern matches' do
        Setting.registration_reject_email_pattern = '?example\\.'
        subject
        expect(new_user).to be_nil
      end

      def new_user
        User.find_by(email: 'test@example.com')
      end
    end

    context 'when registration time range is set' do
      subject do
        post user_registration_path,
             params: { user: { account_attributes: { username: 'test' }, email: 'test@example.com', password: '12345678', password_confirmation: '12345678', agreement: 'true' } },
             headers: { 'Accept-Language' => accept_language }
      end

      shared_examples 'registration with time' do |header, start_hour_val, end_hour_val, secondary_start_hour_val, secondary_end_hour_val, result|
        context header do
          let(:start_hour) { start_hour_val }
          let(:end_hour) { end_hour_val }
          let(:secondary_start_hour) { secondary_start_hour_val }
          let(:secondary_end_hour) { secondary_end_hour_val }

          before do
            Setting.registrations_mode = 'open'
            Setting.registrations_start_hour = start_hour
            Setting.registrations_end_hour = end_hour
            Setting.registrations_secondary_start_hour = secondary_start_hour
            Setting.registrations_secondary_end_hour = secondary_end_hour

            current = Time.now.utc
            today = current.beginning_of_day
            today += 1.day if current.hour >= 10
            travel_to today + 10.hours
          end

          if result
            it 'creates user' do
              subject
              user = User.find_by(email: 'test@example.com')
              expect(user).to_not be_nil
              expect(user.locale).to eq(accept_language)
              expect(user.approved?).to be true
            end
          else
            it 'does not create user' do
              subject
              user = User.find_by(email: 'test@example.com')
              expect(user).to_not be_nil
              expect(user.approved?).to be false
            end
          end
        end
      end

      it_behaves_like 'registration with time', 'time range is not set', 0, 24, 0, 0, true
      it_behaves_like 'registration with time', 'time range is default values', 0, 0, 0, 0, true
      it_behaves_like 'registration with time', 'time range is set', 9, 12, 0, 0, true
      it_behaves_like 'registration with time', 'time range is out of range', 12, 15, 0, 0, false
      it_behaves_like 'registration with time', 'time range is invalid', 20, 15, 0, 0, true
      it_behaves_like 'registration with time', 'secondary time range is set', 0, 4, 9, 12, true
      it_behaves_like 'registration with time', 'secondary time range is out of range', 0, 4, 12, 15, false
      it_behaves_like 'registration with time', 'secondary time range is invalid', 0, 4, 20, 15, false
      it_behaves_like 'registration with time', 'both time range are invalid', 4, 0, 20, 15, true
      it_behaves_like 'registration with time', 'only secondary time range is set', 0, 0, 9, 12, true
    end

    context 'with an invalid date of birth' do
      subject do
        post user_registration_path, params: {
          user: {
            :account_attributes => { username: 'test' },
            :email => 'test@example.com',
            :password => '12345678',
            :password_confirmation => '12345678',
            :agreement => 'true',
            'date_of_birth(1i)' => '2019',
            'date_of_birth(2i)' => '32',
            'date_of_birth(3i)' => '01',
          },
        }
      end

      before do
        Setting.registrations_mode = 'open'
        Setting.min_age = 16
      end

      it 'responds with an error message about the date of birth' do
        expect { subject }.to_not raise_error

        expect(response).to have_http_status(422)
        expect(date_of_birth_error_text).to eq(I18n.t('errors.messages.invalid'))
        expect(User.find_by(email: 'test@example.com')).to be_nil
      end

      def date_of_birth_error_text
        response.parsed_body.css('.user_date_of_birth .error').text
      end
    end
  end

  describe 'DELETE /auth' do
    let(:user) { Fabricate(:user) }

    before { sign_in user }

    it 'returns http not found and keeps user' do
      delete user_registration_path

      expect(response)
        .to have_http_status(404)
      expect(User.find(user.id))
        .to_not be_nil
    end
  end
end
