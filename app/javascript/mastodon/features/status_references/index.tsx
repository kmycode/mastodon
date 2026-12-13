import { useCallback, useEffect } from 'react';

import { defineMessages, FormattedMessage, useIntl } from 'react-intl';

import { useParams } from 'react-router-dom';

import type { List as ImmutableList } from 'immutable';

import { ArrowClockwiseIcon } from '@phosphor-icons/react';
import { Helmet } from '@unhead/react/helmet';

import {
  ColumnHeader,
  ColumnHeaderButton,
} from '@/mastodon/components/column_header';
import StatusList from '@/mastodon/components/status_list';
import { useAppDispatch, useAppSelector } from '@/mastodon/store';
import { fetchStatusReferences } from 'mastodon/actions/interactions';
import { Column } from 'mastodon/components/column';
import { LoadingIndicator } from 'mastodon/components/loading_indicator';

const messages = defineMessages({
  title: {
    id: 'status.status_references_title',
    defaultMessage: 'Post References',
  },
  refresh: { id: 'refresh', defaultMessage: 'Refresh' },
});

const StatusReferences: React.FC<{ multiColumn?: boolean }> = ({
  multiColumn,
}) => {
  const dispatch = useAppDispatch();
  const intl = useIntl();

  const { statusId } = useParams<{ statusId?: string }>();

  const { statusIds, isLoading } = useAppSelector((state) => ({
    statusIds: state.user_lists.getIn(['referred_by', statusId, 'items']) as
      | ImmutableList<string>
      | undefined,
    isLoading: state.user_lists.getIn(
      ['referred_by', statusId, 'isLoading'],
      false,
    ) as boolean,
  }));

  useEffect(() => {
    if (!statusIds) {
      dispatch(fetchStatusReferences(statusId));
    }
  }, [statusIds, dispatch, statusId]);

  const handleRefresh = useCallback(() => {
    dispatch(fetchStatusReferences(statusId));
  }, [dispatch, statusId]);

  if (!statusIds) {
    return (
      <Column>
        <LoadingIndicator />
      </Column>
    );
  }

  const emptyMessage = (
    <FormattedMessage
      id='empty_column.status_references'
      defaultMessage='No one has links this post yet. When someone does, they will show up here.'
    />
  );

  return (
    <Column bindToDocument={!multiColumn}>
      <ColumnHeader
        withBackButton
        title={intl.formatMessage(messages.title)}
        extraButtons={
          <ColumnHeaderButton icon={ArrowClockwiseIcon} onClick={handleRefresh}>
            {intl.formatMessage(messages.refresh)}
          </ColumnHeaderButton>
        }
      />

      <StatusList
        alwaysPrepend
        scrollKey='references'
        statusIds={statusIds}
        isLoading={isLoading}
        hasMore={false}
        onLoadMore={false}
        emptyMessage={emptyMessage}
        bindToDocument={!multiColumn}
        timelineId='status_references'
      />

      <Helmet>
        <meta name='robots' content='noindex' />
      </Helmet>
    </Column>
  );
};

// eslint-disable-next-line import/no-default-export
export default StatusReferences;
