import cors from 'cors';
import express from 'express';
import helmet from 'helmet';
import routes from './routes';
import { handleError, notFound } from './middleware/error.middleware';

export const createApp = () => {
  const app = express();

  app.use(helmet());
  app.use(cors());
  app.use(express.json());

  app.use('/api', routes);

  app.use(notFound);
  app.use(handleError);

  return app;
};
